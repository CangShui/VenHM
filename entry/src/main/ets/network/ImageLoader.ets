import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { CacheStore } from '../foundation/CacheStore';
import { Log } from '../foundation/Log';
import { CacheManager } from '../storage/CacheSettings';
import { HttpClient, ImageTransferProgress } from './HttpClient';
import { imageCacheKey } from './ImageCacheKey';
import { CookieJar } from './CookieJar';
import { ImageTransforms } from './ImageTransforms';
import { ImageRequestConfig } from '../source/ComicSource';
import { ImagePipeline } from './ImagePipeline';
import { RequestCancellation } from './RequestCancellation';

/** The original encoded GIF, after any source response processing. */
export class GifData {
  readonly bytes?: ArrayBuffer;
  readonly path: string;
  constructor(bytes?: ArrayBuffer, path: string = '') {
    this.bytes = bytes;
    this.path = path;
  }

  static fromBytes(bytes: ArrayBuffer): GifData | undefined {
    if (bytes.byteLength < 6) { return undefined; }
    const header = new Uint8Array(bytes, 0, 6);
    return header[0] === 71 && header[1] === 73 && header[2] === 70 && header[3] === 56 &&
      (header[4] === 55 || header[4] === 57) && header[5] === 97 ? new GifData(bytes) : undefined;
  }
}

/**
 * One consumer's hold on a decoded image.
 *
 * The loader owns every PixelMap it returns. A lease is idempotent and only
 * retires *this* consumer: another visible or reused component may still be
 * rendering the same cached map. Widgets therefore release the lease and never
 * call `release()` on `pixelMap` themselves.
 */
export class ImageLease {
  readonly pixelMap: image.PixelMap;
  readonly width: number;
  readonly height: number;
  readonly gif?: GifData;
  private released: boolean = false;
  private holds: number = 1;
  private readonly retire: () => void;
  constructor(pixelMap: image.PixelMap, retire: () => void, width: number = 0, height: number = 0, gif?: GifData) {
    this.pixelMap = pixelMap;
    this.retire = retire;
    this.width = width;
    this.height = height;
    this.gif = gif;
  }
  release(): void {
    if (this.released) { return; }
    this.released = true;
    this.drop();
  }
  private drop(): void {
    if (--this.holds === 0) { this.retire(); }
  }
  /** Preserve the displayed pixels while the album encoder owns a second lease. */
  retain(): ImageLease | undefined {
    if (this.released) { return undefined; }
    this.holds++;
    return new ImageLease(this.pixelMap, (): void => { this.drop(); }, this.width, this.height, this.gif);
  }
}

/** A shareable request is one whose bytes depend only on URL/headers/transform. */
function shareable(config: ImageRequestConfig): boolean {
  return config.method === 'GET' && config.data === undefined &&
    config.onResponse === undefined && config.onLoadFailed === undefined;
}

class SharedEntry {
  percent: number = 0;
  bytesPerSecond: number = 0;
  listeners: Set<ImageTransferProgress> = new Set<ImageTransferProgress>();
  key: string = '';
  consumers: number = 0;
  settled: boolean = false;
  cancelled: boolean = false;
  priority: boolean = false;
  maxWidth: number = 0;
  maxHeight: number = 0;
  promise: Promise<image.PixelMap> | undefined = undefined;
  cancel: () => void = (): void => {};
  cancellation?: RequestCancellation;
  pixel?: image.PixelMap;
  bytes: number = 0;
  width: number = 0;
  height: number = 0;
  gif?: GifData;
}

class DecodedPixels {
  readonly pixel: image.PixelMap;
  readonly width: number;
  readonly height: number;
  gif?: GifData;
  constructor(pixel: image.PixelMap, width: number = 0, height: number = 0) {
    this.pixel = pixel;
    this.width = width;
    this.height = height;
  }
}

class LogicalBinding {
  diskKey: string = '';
  cookieUrl: string = '';
  cookieHeader: string = '';
}

class ImageSlot {
  key: string = '';
  priority: boolean = false;
  resolve: () => void = (): void => {};
  reject: (error: Error) => void = (_error: Error): void => {};
}

/**
 * Image loading with memory + disk cache.
 *
 * Dart original: lib/network/images.dart (`ImageDownloader`) plus the
 * ImageProvider classes. ArkUI's `Image` component accepts a PixelMap directly,
 * so this class resolves a URL to a PixelMap:
 *   - `file://` paths are decoded straight from the sandbox;
 *   - http(s) URLs are downloaded once into the shared disk cache and reused
 *     across app restarts, until that cache's byte cap evicts them by LRU.
 *
 * Source configuration is resolved before entry; required pixel scripts are
 * applied before writing cache, and their text is part of the hashed identity.
 *
 * Disk persistence goes through {@link CacheStore} (owned by `CacheManager`),
 * which provides byte accounting, the size cap and LRU eviction. A cache problem
 * is always a miss, never an image failure: `CacheStore.get` does not throw, and
 * a failed write is logged after the decoded image has already been produced.
 */
export class ImageLoader {
  /** Bounded producer concurrency: the reader mounts many images at once. */
  private static readonly SHARED_LIMIT: number = 4;
  private static active: number = 0;
  private static readonly waiting: ImageSlot[] = [];
  /** Separate local-disk decode concurrency so slow HTTP never blocks cached back-scrolls. */
  private static readonly DISK_LIMIT: number = 4;
  private static diskActive: number = 0;
  private static readonly diskWaiting: Array<() => void> = [];
  /** In-flight shareable requests keyed by hashed identity. */
  private static readonly shared: Map<string, SharedEntry> = new Map<string, SharedEntry>();
  private static readonly leaseCache: Map<string, SharedEntry> = new Map<string, SharedEntry>();
  private static leaseBytes: number = 0;
  private static readonly LEASE_BYTES: number = 64 * 1024 * 1024;
  private static readonly READER_LEASE_BYTES: number = 256 * 1024 * 1024;
  private static readonly DEFAULT_LEASE_COUNT: number = 24;
  private static readonly READER_LEASE_COUNT: number = 180;
  private static readerActive: boolean = false;
  private static readonly LOGICAL_LIMIT: number = 2048;
  private static readonly logicalBindings: Map<string, LogicalBinding> = new Map<string, LogicalBinding>();

  private static readonly consumers: Map<string, () => void> = new Map<string, () => void>();

  /** Expand the decoded-bitmap budget while the reader is open, and trim on exit. */
  static setReaderActive(active: boolean): void {
    if (ImageLoader.readerActive === active) { return; }
    ImageLoader.readerActive = active;
    if (!active) { ImageLoader.trimLeases(); }
  }

  /** Release all unreferenced decoded bitmaps under OS memory pressure; active leases stay intact. */
  static onMemoryPressure(): void {
    const idleKeys: string[] = [];
    for (const key of ImageLoader.leaseCache.keys()) {
      const entry = ImageLoader.leaseCache.get(key);
      if (entry !== undefined && entry.consumers === 0) {
        idleKeys.push(key);
      }
    }
    for (let i = 0; i < idleKeys.length; i++) {
      const entry = ImageLoader.leaseCache.get(idleKeys[i]);
      if (entry === undefined || entry.consumers > 0) { continue; }
      ImageLoader.leaseCache.delete(idleKeys[i]);
      ImageLoader.leaseBytes = Math.max(0, ImageLoader.leaseBytes - entry.bytes);
      ImageLoader.releasePixel(entry);
    }
    ImageLoader.memory.clear();
  }

  private static maxLeaseBytes(): number {
    return ImageLoader.readerActive ? ImageLoader.READER_LEASE_BYTES : ImageLoader.LEASE_BYTES;
  }

  private static maxLeaseCount(): number {
    return ImageLoader.readerActive ? ImageLoader.READER_LEASE_COUNT : ImageLoader.DEFAULT_LEASE_COUNT;
  }

  private static async acquireDiskSlot(): Promise<void> {
    if (ImageLoader.diskActive < ImageLoader.DISK_LIMIT) { ImageLoader.diskActive++; return; }
    await new Promise<void>((resolve: () => void) => { ImageLoader.diskWaiting.push(resolve); });
  }

  private static releaseDiskSlot(): void {
    const next = ImageLoader.diskWaiting.shift();
    if (next !== undefined) { next(); } else { ImageLoader.diskActive--; }
  }

  static cancelOwned(trace: string): void {
    const cancel = ImageLoader.consumers.get(trace);
    if (cancel !== undefined) { cancel(); }
    else { ImageTransforms.cancel(trace); }
  }
  static ownsRequest(config: ImageRequestConfig): boolean {
    // A cancellable transform must not borrow a shared in-flight native job:
    // cancelling consumer A could otherwise reject consumer B's same-URL image.
    return !shareable(config);
  }

  private static async acquireSlot(key: string, priority: boolean): Promise<void> {
    if (ImageLoader.active < ImageLoader.SHARED_LIMIT) { ImageLoader.active++; return; }
    await new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
      const entry = new ImageSlot();
      entry.key = key;
      entry.priority = priority;
      entry.resolve = resolve;
      entry.reject = reject;
      if (priority) { ImageLoader.waiting.unshift(entry); }
      else { ImageLoader.waiting.push(entry); }
    });
  }

  private static releaseSlot(): void {
    const priorityIndex = ImageLoader.waiting.findIndex((entry: ImageSlot): boolean => entry.priority);
    const next = priorityIndex >= 0
      ? ImageLoader.waiting.splice(priorityIndex, 1)[0]
      : ImageLoader.waiting.shift();
    if (next !== undefined) { next.resolve(); } else { ImageLoader.active--; }
  }

  private static decodedKey(key: string, maxWidth: number, maxHeight: number = 0): string {
    const width = Number.isFinite(maxWidth) && maxWidth > 0 ? Math.ceil(maxWidth) : 0;
    const height = Number.isFinite(maxHeight) && maxHeight > 0 ? Math.ceil(maxHeight) : 0;
    return width > 0 || height > 0 ? `${key}:size=${width}x${height}` : key;
  }

  /** Promote the focused page ahead of prefetched neighbors of the same decode size. */
  static promoteRequest(config: ImageRequestConfig, maxWidth: number = 0, maxHeight: number = 0): void {
    if (config.url.length === 0 || !shareable(config)) { return; }
    const key = ImageLoader.decodedKey(
      imageCacheKey(config.url, config.headers, CookieJar.header(config.url), config.modifyImage), maxWidth, maxHeight);
    const entry = ImageLoader.shared.get(key);
    if (entry === undefined || entry.settled) { return; }
    entry.priority = true;
    const index = ImageLoader.waiting.findIndex((item: ImageSlot): boolean => item.key === key);
    if (index >= 0) {
      const item = ImageLoader.waiting.splice(index, 1)[0];
      item.priority = true;
      ImageLoader.waiting.unshift(item);
    }
  }

  private static readonly memory: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private static readonly MEMORY_LIMIT: number = 24;
  private static readonly pending: Map<string, Promise<image.PixelMap>> = new Map<string, Promise<image.PixelMap>>();

  private static store: CacheStore | undefined = undefined;

  /**
   * Shared size-capped disk cache, or undefined when it is unavailable (no
   * AppContext yet, Previewer, unreadable sandbox). Images still load then; they
   * are simply not persisted, so a cache problem can never fail a picture.
   */
  private static diskCache(): CacheStore | undefined {
    if (ImageLoader.store !== undefined) {
      return ImageLoader.store;
    }
    try {
      ImageLoader.store = CacheManager.imageStore();
      return ImageLoader.store;
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      Log.warn('ImageLoader', `磁盘缓存不可用，本次只用内存缓存：${message}`);
      return undefined;
    }
  }

  private static async decodeSource(source: image.ImageSource, maxWidth: number,
    maxHeight: number = 0): Promise<DecodedPixels> {
    const widthBounded = Number.isFinite(maxWidth) && maxWidth > 0;
    const heightBounded = Number.isFinite(maxHeight) && maxHeight > 0;
    if (!widthBounded && !heightBounded) {
      const pixel = await source.createPixelMap();
      const dims = await ImageLoader.readPixelDimensions(pixel);
      return new DecodedPixels(pixel, dims[0], dims[1]);
    }
    const info = await source.getImageInfo();
    const width = Number(info.size.width);
    const height = Number(info.size.height);
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0) {
      const pixel = await source.createPixelMap();
      const dims = await ImageLoader.readPixelDimensions(pixel);
      return new DecodedPixels(pixel, dims[0], dims[1]);
    }
    const scale = Math.min(1, widthBounded ? maxWidth / width : 1, heightBounded ? maxHeight / height : 1);
    if (scale === 1) {
      return new DecodedPixels(await source.createPixelMap(), width, height);
    }
    const targetWidth = Math.max(1, Math.round(width * scale));
    const targetHeight = Math.max(1, Math.round(height * scale));
    const pixel = await source.createPixelMap({ desiredSize: { width: targetWidth, height: targetHeight } });
    return new DecodedPixels(pixel, targetWidth, targetHeight);
  }

  private static async readPixelDimensions(pixel: image.PixelMap): Promise<[number, number]> {
    try {
      const info = await pixel.getImageInfo();
      const width = Number(info.size.width);
      const height = Number(info.size.height);
      if (Number.isFinite(width) && Number.isFinite(height) && width > 0 && height > 0) {
        return [width, height];
      }
    } catch (error) {
      // Fakes in unit tests may omit getImageInfo; callers fall back gracefully.
    }
    return [0, 0];
  }

  private static pixelBytes(pixel: image.PixelMap, width: number, height: number): number {
    try {
      const count = pixel.getPixelBytesNumber();
      if (Number.isFinite(count) && count > 0) { return count; }
    } catch (error) {
      // Fakes in unit tests may omit getPixelBytesNumber.
    }
    return width > 0 && height > 0 ? width * height * 4 : 0;
  }

  private static async decodeBytes(bytes: ArrayBuffer, maxWidth: number = 0,
    maxHeight: number = 0, keepGif: boolean = true): Promise<DecodedPixels> {
    const source = image.createImageSource(bytes);
    try {
      const decoded = await ImageLoader.decodeSource(source, maxWidth, maxHeight);
      if (keepGif) { decoded.gif = GifData.fromBytes(bytes); }
      return decoded;
    }
    finally { await source.release(); }
  }

  private static async decodePlainBytes(bytes: ArrayBuffer, maxWidth: number = 0,
    maxHeight: number = 0): Promise<image.PixelMap> {
    return (await ImageLoader.decodeBytes(bytes, maxWidth, maxHeight, false)).pixel;
  }

  /**
   * Diagnostic note recorded with every cache write: which identity inputs
   * produced the key. Values are never logged (URLs, headers, cookies and pixel
   * script text stay off disk) - only presence and counts, so a future identity
   * change (`ImageCacheKey`) is diagnosable from the log without weakening it.
   */
  private static identityNote(key: string, headerCount: number, hasCookie: boolean,
    transformLength: number): string {
    return `键前缀=${key.substring(0, 8)}；头部数=${headerCount}；` +
      `Cookie=${hasCookie ? '参与身份' : '空'}；像素变换=${transformLength > 0 ? '参与身份' : '无'}`;
  }

  private static async decodeFile(path: string, maxWidth: number = 0,
    maxHeight: number = 0): Promise<DecodedPixels> {
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    try {
      const source = image.createImageSource(file.fd);
      try {
        const decoded = await ImageLoader.decodeSource(source, maxWidth, maxHeight);
        if (path.toLowerCase().endsWith('.gif')) { decoded.gif = new GifData(undefined, path); }
        return decoded;
      }
      finally { await source.release(); }
    } finally {
      fs.closeSync(file);
    }
  }

  private static remember(url: string, pixelMap: image.PixelMap): void {
    if (ImageLoader.memory.size >= ImageLoader.MEMORY_LIMIT) {
      const firstKey = ImageLoader.memory.keys().next().value as string;
      ImageLoader.memory.delete(firstKey);
    }
    ImageLoader.memory.set(url, pixelMap);
  }

  private static releasePixel(entry: SharedEntry): void {
    const pixel = entry.pixel;
    entry.pixel = undefined;
    entry.gif = undefined;
    if (pixel !== undefined) {
      pixel.release().catch((): void => { Log.warn('ImageLoader', '图片缓存释放失败'); });
    }
  }

  private static populateLeaseEntry(entry: SharedEntry, decoded: DecodedPixels): void {
    entry.pixel = decoded.pixel;
    entry.width = decoded.width;
    entry.height = decoded.height;
    entry.gif = decoded.gif;
    entry.bytes = ImageLoader.pixelBytes(decoded.pixel, decoded.width, decoded.height) +
      (decoded.gif?.bytes?.byteLength ?? 0);
  }

  private static trimLeases(): void {
    const byteCap = ImageLoader.maxLeaseBytes();
    const countCap = ImageLoader.maxLeaseCount();
    for (const key of ImageLoader.leaseCache.keys()) {
      const entry = ImageLoader.leaseCache.get(key)!;
      if (ImageLoader.leaseBytes <= byteCap && ImageLoader.leaseCache.size <= countCap) { break; }
      if (entry.consumers > 0) { continue; }
      ImageLoader.leaseCache.delete(key);
      ImageLoader.leaseBytes = Math.max(0, ImageLoader.leaseBytes - entry.bytes);
      ImageLoader.releasePixel(entry);
    }
  }

  private static storeLeaseEntry(key: string, entry: SharedEntry): void {
    const existing = ImageLoader.leaseCache.get(key);
    if (existing !== undefined && existing !== entry) {
      ImageLoader.leaseCache.delete(key);
      ImageLoader.leaseBytes = Math.max(0, ImageLoader.leaseBytes - existing.bytes);
      if (existing.consumers === 0) {
        ImageLoader.releasePixel(existing);
      }
    }
    ImageLoader.leaseCache.set(key, entry);
    ImageLoader.leaseBytes += entry.bytes;
    ImageLoader.trimLeases();
  }

  private static validBinding(logicalKey: string): LogicalBinding | undefined {
    if (logicalKey.length === 0) { return undefined; }
    const binding = ImageLoader.logicalBindings.get(logicalKey);
    if (binding === undefined) { return undefined; }
    if (CookieJar.header(binding.cookieUrl) !== binding.cookieHeader) {
      ImageLoader.logicalBindings.delete(logicalKey);
      return undefined;
    }
    ImageLoader.logicalBindings.delete(logicalKey);
    ImageLoader.logicalBindings.set(logicalKey, binding);
    return binding;
  }

  static bindLogical(logicalKey: string, diskKey: string, cookieUrl: string): void {
    if (logicalKey.length === 0 || diskKey.length === 0) { return; }
    ImageLoader.logicalBindings.delete(logicalKey);
    if (ImageLoader.logicalBindings.size >= ImageLoader.LOGICAL_LIMIT) {
      const oldest = ImageLoader.logicalBindings.keys().next();
      if (!oldest.done && oldest.value !== undefined) {
        ImageLoader.logicalBindings.delete(oldest.value);
      }
    }
    const binding = new LogicalBinding();
    binding.diskKey = diskKey;
    binding.cookieUrl = cookieUrl;
    binding.cookieHeader = CookieJar.header(cookieUrl);
    ImageLoader.logicalBindings.set(logicalKey, binding);
  }

  /** Zero-latency synchronous lease lookup for off-screen pages revisited during reading. */
  static acquireMemoryLogical(logicalKey: string, trace: string, maxWidth: number = 0,
    maxHeight: number = 0): ImageLease | undefined {
    const binding = ImageLoader.validBinding(logicalKey);
    if (binding === undefined) { return undefined; }
    const key = ImageLoader.decodedKey(binding.diskKey, maxWidth, maxHeight);
    const cached = ImageLoader.leaseCache.get(key);
    if (cached === undefined || cached.pixel === undefined) { return undefined; }
    ImageLoader.leaseCache.delete(key);
    ImageLoader.leaseCache.set(key, cached);
    cached.consumers++;
    const store = ImageLoader.diskCache();
    if (store !== undefined) {
      try { store.touch(binding.diskKey); } catch (error) { /* optional on test doubles */ }
    }
    Log.audit(trace, '图片逻辑内存命中', '直接复用已解码内存缓存；跳过队列与源钩子');
    return new ImageLease(cached.pixel, (): void => { ImageLoader.releaseConsumer(key, cached); },
      cached.width, cached.height, cached.gif);
  }

  /** True when a revisited page is already on local disk and can bypass network/hook queues. */
  static hasDiskLogical(logicalKey: string): boolean {
    const binding = ImageLoader.validBinding(logicalKey);
    if (binding === undefined) { return false; }
    const store = ImageLoader.diskCache();
    if (store === undefined) { return false; }
    try { return store.has(binding.diskKey); }
    catch (error) { return false; }
  }

  /** Fast local-disk decode path independent of slow in-flight network downloads. */
  static async acquireDiskLogical(logicalKey: string, trace: string,
    shouldContinue: () => boolean = (): boolean => true, maxWidth: number = 0,
    maxHeight: number = 0): Promise<ImageLease | undefined> {
    const immediate = ImageLoader.acquireMemoryLogical(logicalKey, trace, maxWidth, maxHeight);
    if (immediate !== undefined) { return immediate; }
    const binding = ImageLoader.validBinding(logicalKey);
    const store = ImageLoader.diskCache();
    if (binding === undefined || store === undefined) { return undefined; }
    const diskKey = binding.diskKey;
    const key = ImageLoader.decodedKey(diskKey, maxWidth, maxHeight);
    let entry = ImageLoader.shared.get(key);
    if (entry === undefined) {
      const created = new SharedEntry();
      created.key = key;
      created.maxWidth = maxWidth;
      created.maxHeight = maxHeight;
      created.promise = ImageLoader.produceFromDisk(key, diskKey, trace, created, store);
      ImageLoader.shared.set(key, created);
      entry = created;
    }
    const joined = entry;
    joined.consumers++;
    let held = true;
    const retire = (): void => {
      if (!held) { return; }
      held = false;
      ImageLoader.consumers.delete(trace);
      ImageLoader.releaseConsumer(key, joined);
    };
    let rejectCancelled: (error: Error) => void = (_error: Error): void => {};
    const cancelled = new Promise<image.PixelMap>((_resolve, reject: (error: Error) => void) => {
      rejectCancelled = reject;
    });
    ImageLoader.consumers.set(trace, (): void => {
      retire();
      rejectCancelled(new Error('IMAGE_REQUEST_CANCELLED'));
    });
    try {
      const pending = joined.promise;
      if (pending === undefined) { retire(); return undefined; }
      const pixel = await Promise.race([pending, cancelled]);
      if (joined.cancelled || !shouldContinue()) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
      ImageLoader.consumers.delete(trace);
      return new ImageLease(pixel, retire, joined.width, joined.height, joined.gif);
    } catch (error) {
      retire();
      const message = String(error);
      if (message.indexOf('DISK_CACHE_MISS') >= 0) {
        ImageLoader.logicalBindings.delete(logicalKey);
        return undefined;
      }
      throw new Error(message);
    }
  }

  private static async produceFromDisk(key: string, diskKey: string, trace: string,
    entry: SharedEntry, store: CacheStore): Promise<image.PixelMap> {
    try {
      await ImageLoader.acquireDiskSlot();
      try {
        if (entry.cancelled) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
        const cached = await store.getAsync(diskKey);
        if (cached === undefined) { throw new Error('DISK_CACHE_MISS'); }
        let decoded: DecodedPixels;
        try {
          decoded = await ImageLoader.decodeBytes(cached, entry.maxWidth, entry.maxHeight);
        } catch (decodeError) {
          try { store.remove(diskKey); } catch (removeError) { /* ignore */ }
          throw new Error('DISK_CACHE_MISS');
        }
        if (entry.cancelled) {
          decoded.pixel.release().catch((): void => {});
          throw new Error('IMAGE_REQUEST_CANCELLED');
        }
        entry.settled = true;
        ImageLoader.populateLeaseEntry(entry, decoded);
        ImageLoader.storeLeaseEntry(key, entry);
        Log.audit(trace, '图片逻辑磁盘命中', '直接解码本地缓存；跳过网络队列与源钩子');
        return decoded.pixel;
      } finally {
        ImageLoader.releaseDiskSlot();
      }
    } catch (error) {
      entry.settled = true;
      if (ImageLoader.shared.get(key) === entry) { ImageLoader.shared.delete(key); }
      throw new Error(String(error));
    }
  }

  /**
   * Reference-counted acquisition used by reader/cover components.
   *
   * Shareable requests coalesce into one bounded producer, so a remount or a
   * second visible consumer of the same page does not download, de-obfuscate or
   * decode again. `shouldContinue` is only an advisory view check; the producer
   * keeps running while another consumer still holds a lease.
   */
  static async acquireRequest(config: ImageRequestConfig, trace: string,
    shouldContinue: () => boolean = (): boolean => true, thumbnail: boolean = false,
    priority: boolean = false, maxWidth: number = 0, maxHeight: number = 0,
    logicalKey: string = '', onImageProgress?: ImageTransferProgress): Promise<ImageLease> {
    void thumbnail;
    if (!shouldContinue()) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
    if (config.url.length === 0) { throw new Error('图片地址为空'); }
    if (!shareable(config)) {
      if (logicalKey.length > 0) {
        return await ImageLoader.acquireDynamicCached(config, logicalKey, trace, shouldContinue, maxWidth, maxHeight,
          onImageProgress);
      }
      // Dynamic request: private pipeline run owned by exactly this consumer.
      const bytes = await ImagePipeline.fetch(config, trace, shouldContinue, onImageProgress);
      const decoded = await ImageLoader.decodeBytes(bytes, maxWidth, maxHeight);
      const pixel = decoded.pixel;
      let done = false;
      return new ImageLease(pixel, (): void => {
        if (done) { return; }
        done = true;
        ImageTransforms.cancel(trace);
        pixel.release().catch((error: Object) => {
          Log.audit(trace, '图片租赁释放异常', '动态请求PixelMap释放失败，不记录地址');
        });
      }, decoded.width, decoded.height, decoded.gif);
    }

    const diskKey = imageCacheKey(config.url, config.headers, CookieJar.header(config.url), config.modifyImage);
    const key = ImageLoader.decodedKey(diskKey, maxWidth, maxHeight);
    const cached = ImageLoader.leaseCache.get(key);
    if (cached !== undefined && cached.pixel !== undefined) {
      ImageLoader.leaseCache.delete(key);
      ImageLoader.leaseCache.set(key, cached);
      cached.consumers++;
      if (logicalKey.length > 0) { ImageLoader.bindLogical(logicalKey, diskKey, config.url); }
      Log.audit(trace, '图片租约返回', '命中已解码的内存缓存；未重复下载或变换');
      return new ImageLease(cached.pixel, (): void => { ImageLoader.releaseConsumer(key, cached); },
        cached.width, cached.height, cached.gif);
    }
    let entry = ImageLoader.shared.get(key);
    if (entry === undefined) {
      const created = new SharedEntry();
      created.key = key;
      created.priority = priority;
      created.maxWidth = maxWidth;
      created.maxHeight = maxHeight;
      created.promise = ImageLoader.produceShared(key, diskKey, config, trace, created);
      ImageLoader.shared.set(key, created);
      entry = created;
    } else {
      if (priority) {
        entry.priority = true;
        ImageLoader.promoteRequest(config, maxWidth, maxHeight);
      }
      Log.audit(trace, '图片租约合并', '相同身份已在下载/解码；共享同一次结果');
    }
    const joined = entry;
    if (onImageProgress !== undefined) {
      joined.listeners.add(onImageProgress);
      onImageProgress(joined.percent, joined.bytesPerSecond);
    }
    joined.consumers++;
    let held = true;
    const retire = (): void => {
      if (!held) { return; }
      held = false;
      if (onImageProgress !== undefined) { joined.listeners.delete(onImageProgress); }
      ImageLoader.consumers.delete(trace);
      ImageLoader.releaseConsumer(key, joined);
    };
    let rejectCancelled: (error: Error) => void = (_error: Error): void => {};
    const cancelled = new Promise<image.PixelMap>((_resolve, reject: (error: Error) => void) => {
      rejectCancelled = reject;
    });
    ImageLoader.consumers.set(trace, (): void => {
      retire();
      rejectCancelled(new Error('IMAGE_REQUEST_CANCELLED'));
    });
    try {
      const pending = joined.promise;
      if (pending === undefined) { throw new Error('图片生产任务不可用'); }
      const pixel = await Promise.race([pending, cancelled]);
      if (joined.cancelled || !shouldContinue()) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
      if (onImageProgress !== undefined) { joined.listeners.delete(onImageProgress); }
      ImageLoader.consumers.delete(trace);
      if (logicalKey.length > 0) { ImageLoader.bindLogical(logicalKey, diskKey, config.url); }
      return new ImageLease(pixel, retire, joined.width, joined.height, joined.gif);
    } catch (error) {
      retire();
      throw new Error(String(error));
    }
  }

  /**
   * Component-scoped dynamic image (e.g. E-Hentai/ComicK/MangaDex `onLoadFailed`
   * or `onResponse` decryption): keeps per-consumer cancellation while fetching,
   * then retains the validated bytes in disk + memory lease caches by page identity.
   */
  private static async acquireDynamicCached(config: ImageRequestConfig, logicalKey: string,
    trace: string, shouldContinue: () => boolean, maxWidth: number, maxHeight: number,
    onImageProgress?: ImageTransferProgress): Promise<ImageLease> {
    const diskKey = imageCacheKey(`logical:${logicalKey}`, new Map<string, string>(),
      CookieJar.header(config.url), config.modifyImage);
    const key = ImageLoader.decodedKey(diskKey, maxWidth, maxHeight);
    const memCached = ImageLoader.leaseCache.get(key);
    if (memCached !== undefined && memCached.pixel !== undefined) {
      ImageLoader.leaseCache.delete(key);
      ImageLoader.leaseCache.set(key, memCached);
      memCached.consumers++;
      ImageLoader.bindLogical(logicalKey, diskKey, config.url);
      return new ImageLease(memCached.pixel, (): void => { ImageLoader.releaseConsumer(key, memCached); },
        memCached.width, memCached.height, memCached.gif);
    }
    const store = ImageLoader.diskCache();
    if (store !== undefined) {
      const saved = await store.getAsync(diskKey);
      if (saved !== undefined) {
        if (!shouldContinue()) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
        try {
          const decoded = await ImageLoader.decodeBytes(saved, maxWidth, maxHeight);
          if (!shouldContinue()) {
            await decoded.pixel.release();
            throw new Error('IMAGE_REQUEST_CANCELLED');
          }
          const diskEntry = new SharedEntry();
          diskEntry.key = key;
          diskEntry.settled = true;
          diskEntry.consumers = 1;
          ImageLoader.populateLeaseEntry(diskEntry, decoded);
          ImageLoader.storeLeaseEntry(key, diskEntry);
          ImageLoader.bindLogical(logicalKey, diskKey, config.url);
          return new ImageLease(decoded.pixel, (): void => { ImageLoader.releaseConsumer(key, diskEntry); },
            decoded.width, decoded.height, decoded.gif);
        } catch (decodeError) {
          if (String(decodeError).indexOf('IMAGE_REQUEST_CANCELLED') >= 0) { throw new Error(String(decodeError)); }
          try { store.remove(diskKey); } catch (removeError) { /* ignore */ }
        }
      }
    }
    const bytes = await ImagePipeline.fetch(config, trace, shouldContinue, onImageProgress);
    const decoded = await ImageLoader.decodeBytes(bytes, maxWidth, maxHeight);
    if (!shouldContinue()) {
      await decoded.pixel.release();
      throw new Error('IMAGE_REQUEST_CANCELLED');
    }
    const entry = new SharedEntry();
    entry.key = key;
    entry.settled = true;
    entry.consumers = 1;
    ImageLoader.populateLeaseEntry(entry, decoded);
    ImageLoader.storeLeaseEntry(key, entry);
    if (store !== undefined) {
      try { await store.putAsync(diskKey, bytes); }
      catch (cacheError) { Log.audit(trace, '图片缓存跳过', '动态图片缓存未写入，图片已返回'); }
    }
    ImageLoader.bindLogical(logicalKey, diskKey, config.url);
    return new ImageLease(decoded.pixel, (): void => { ImageLoader.releaseConsumer(key, entry); },
      decoded.width, decoded.height, decoded.gif);
  }

  private static releaseConsumer(key: string, entry: SharedEntry): void {
    entry.consumers--;
    if (entry.consumers > 0) { return; }
    if (!entry.settled) {
      // The last consumer left before the image existed: stop the transfer so a
      // fast scroll does not keep downloading pages nobody is looking at.
      entry.cancelled = true;
      entry.cancel();
      const slot = ImageLoader.waiting.findIndex((item: ImageSlot) => item.key === key);
      if (slot >= 0) { ImageLoader.waiting.splice(slot, 1)[0].reject(new Error('IMAGE_REQUEST_CANCELLED')); }
      if (ImageLoader.shared.get(key) === entry) { ImageLoader.shared.delete(key); }
      return;
    }
    // Settled pixels stay in the memory cache for instant reuse.
    if (ImageLoader.shared.get(key) === entry) { ImageLoader.shared.delete(key); }
    if (ImageLoader.leaseCache.get(key) !== entry) { ImageLoader.releasePixel(entry); }
    else { ImageLoader.trimLeases(); }
  }

  private static async produceShared(key: string, diskKey: string, config: ImageRequestConfig, trace: string,
    entry: SharedEntry): Promise<image.PixelMap> {
    entry.cancellation = new RequestCancellation();
    entry.cancel = (): void => {
      entry.cancellation?.cancel();
      ImageTransforms.cancel(trace);
      Log.audit(trace, '图片生产取消', '最后一个消费者离开；取消传输和后台变换');
    };
    try {
      await ImageLoader.acquireSlot(key, entry.priority);
      try {
        if (entry.cancelled) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
        const decoded = await ImageLoader.loadTransformed(config, diskKey, trace, entry.cancellation,
          entry.maxWidth, entry.maxHeight, (percent: number, bytesPerSecond: number): void => {
            entry.percent = percent;
            entry.bytesPerSecond = bytesPerSecond;
            entry.listeners.forEach((notify: ImageTransferProgress): void => { notify(percent, bytesPerSecond); });
          });
        const pixel = decoded.pixel;
        if (entry.cancelled) {
          pixel.release().catch((error: Object) => {
            Log.audit(trace, '图片晚到释放异常', '取消后完成的图片释放失败，不记录地址');
          });
          throw new Error('IMAGE_REQUEST_CANCELLED');
        }
        entry.settled = true;
        ImageLoader.populateLeaseEntry(entry, decoded);
        ImageLoader.storeLeaseEntry(key, entry);
        Log.audit(trace, '图片租约返回', '下载/变换/解码完成并加入内存缓存');
        return pixel;
      } finally { ImageLoader.releaseSlot(); }
    } catch (error) {
      Log.audit(trace, '图片租约异常', '读取/下载/变换/解码未完成；未返回成功图片');
      entry.settled = true;
      if (ImageLoader.shared.get(key) === entry) { ImageLoader.shared.delete(key); }
      throw new Error(String(error));
    }
  }

  /** Shared-path producer: disk cache first, then transform + atomic write. */
  private static async loadTransformed(config: ImageRequestConfig, key: string,
    trace: string, cancellation?: RequestCancellation, maxWidth: number = 0,
    maxHeight: number = 0, onImageProgress?: ImageTransferProgress): Promise<DecodedPixels> {
    const url = config.url;
    if (url.startsWith('file://')) {
      const path = url.substring('file://'.length);
      if (config.modifyImage.length === 0) { return ImageLoader.decodeFile(path, maxWidth, maxHeight); }
      const handle = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let bytes: ArrayBuffer;
      try {
        bytes = new ArrayBuffer(fs.statSync(path).size);
        const count = fs.readSync(handle.fd, bytes);
        if (count !== bytes.byteLength) { throw new Error('本地图片读取不完整'); }
      } finally { fs.closeSync(handle); }
      const modified = await ImageTransforms.apply(bytes, config.modifyImage, trace);
      return ImageLoader.decodeBytes(modified, maxWidth, maxHeight);
    }
    const store = ImageLoader.diskCache();
    if (store !== undefined) {
      const cached = await store.getAsync(key);
      if (cached !== undefined) {
        try { return await ImageLoader.decodeBytes(cached, maxWidth, maxHeight); }
        catch (error) {
          store.remove(key);
          Log.audit(trace, '缓存拒绝', '已有缓存不能解码，只删除当前项，重新下载一次');
        }
      }
    }
    const response = await HttpClient.getBytes(url, config.headers, trace, cancellation, onImageProgress);
    if (!response.ok || response.bytes === undefined) { throw new Error(`图片HTTP ${response.status}`); }
    const bytes = await ImageTransforms.apply(response.bytes, config.modifyImage, trace,
      (): boolean => !cancellation?.cancelled);
    if (cancellation?.cancelled) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
    const decoded = await ImageLoader.decodeBytes(bytes, maxWidth, maxHeight);
    if (store === undefined) {
      return decoded;
    }
    try {
      await store.putAsync(key, bytes);
      Log.audit(trace, '图片缓存保存', `有效图片已写入容量受限缓存；字节=${bytes.byteLength}；` +
        ImageLoader.identityNote(key, config.headers.size,
          CookieJar.header(config.url).length > 0, config.modifyImage.length));
    } catch (error) {
      // Oversized single entry or a full/unwritable disk: the picture still
      // renders, it just is not persisted.
      Log.audit(trace, '图片缓存跳过', '缓存未写入，图片已返回；下次重新下载');
    }
    return decoded;
  }

  static async loadRequest(config: ImageRequestConfig, trace: string,
    shouldContinue: () => boolean = (): boolean => true): Promise<image.PixelMap> {
    if (!shouldContinue()) {
      Log.audit(trace, '图片加载拒绝', '页面/任务已取消，未进入缓存/HTTP');
      throw new Error('IMAGE_REQUEST_CANCELLED');
    }
    if (!ImageLoader.ownsRequest(config)) {
      const shared = await ImageLoader.load(config.url, config.headers, config.modifyImage, trace);
      // The cache owns shared PixelMaps; a cancelled consumer must not release one.
      if (!shouldContinue()) { throw new Error('IMAGE_REQUEST_CANCELLED'); }
      return shared;
    }
    // Callbacks/bodies own cancellation and must not share an in-flight job.
    Log.audit(trace, '图片动态缓存策略', '有正文/回调/非GET，独立请求绕过共享缓存；保留逐阶段取消');
    const bytes = await ImagePipeline.fetch(config, trace, shouldContinue);
    const decoder = image.createImageSource(bytes);
    try {
      const pixelMap = await decoder.createPixelMap();
      if (!shouldContinue()) { await pixelMap.release(); throw new Error('IMAGE_REQUEST_CANCELLED'); }
      return pixelMap;
    } finally { await decoder.release(); }
  }

  /**
   * Resolve a page/cover URL to a PixelMap.
   * Throws when the resource cannot be fetched or decoded.
   */
  static async load(url: string, headers?: Map<string, string>, transform: string = '',
    trace: string = `image-${Date.now()}`): Promise<image.PixelMap> {
    Log.audit(trace, '图片加载到达', `本地=${url.startsWith('file://')}；像素变换=${transform.length > 0}；头部数=${headers?.size ?? 0}`);
    if (url.length === 0) {
      Log.audit(trace, '图片加载拒绝', '地址为空；未进入文件/网络层');
      throw new Error('图片地址为空');
    }
    const key = imageCacheKey(url, headers ?? new Map<string, string>(), CookieJar.header(url), transform);
    const cached = ImageLoader.memory.get(key);
    if (cached !== undefined) {
      Log.audit(trace, '图片加载返回', '命中会话隔离的内存缓存');
      return cached;
    }
    const pending = ImageLoader.pending.get(key);
    if (pending !== undefined) {
      Log.audit(trace, '图片加载合并', '相同身份已有请求，等待原请求；不并发覆盖缓存文件');
      return pending;
    }
    const request = ImageLoader.loadUncached(url, headers, transform, key, trace);
    ImageLoader.pending.set(key, request);
    try {
      const pixelMap = await request;
      ImageLoader.remember(key, pixelMap);
      Log.audit(trace, '图片加载返回', '解码完成并加入内存缓存');
      return pixelMap;
    } catch (error) {
      Log.audit(trace, '图片加载异常', '读取/下载/变换/解码未完成；不返回成功图片');
      throw new Error(String(error));
    } finally { ImageLoader.pending.delete(key); }
  }

  private static async loadUncached(url: string, headers: Map<string, string> | undefined, transform: string,
    key: string, trace: string): Promise<image.PixelMap> {
    if (url.startsWith('file://')) {
      const path = url.substring('file://'.length);
      if (transform.length === 0) { return (await ImageLoader.decodeFile(path)).pixel; }
      const handle = fs.openSync(path, fs.OpenMode.READ_ONLY);
      let bytes: ArrayBuffer;
      try {
        bytes = new ArrayBuffer(fs.statSync(path).size);
        const count = fs.readSync(handle.fd, bytes);
        if (count !== bytes.byteLength) { throw new Error('本地图片读取不完整'); }
      } finally { fs.closeSync(handle); }
      const modified = await ImageTransforms.apply(bytes, transform, trace);
      const decoder = image.createImageSource(modified);
      try { return await decoder.createPixelMap(); }
      finally { await decoder.release(); }
    }
    const store = ImageLoader.diskCache();
    if (store !== undefined) {
      const cached = await store.getAsync(key);
      if (cached !== undefined) {
        try { return await ImageLoader.decodePlainBytes(cached); }
        catch (error) {
          store.remove(key);
          Log.audit(trace, '缓存拒绝', '已有缓存不能解码，只删除当前项，重新下载一次');
        }
      }
    }
    Log.audit(trace, '图片网络请求', '开始下载；URL、Cookie、授权头不落盘');
    const response = await HttpClient.getBytes(url, headers, trace);
    if (!response.ok || response.bytes === undefined) { throw new Error(`图片HTTP ${response.status}`); }
    const bytes = await ImageTransforms.apply(response.bytes, transform, trace);
    const decoder = image.createImageSource(bytes);
    let pixelMap: image.PixelMap;
    try { pixelMap = await decoder.createPixelMap(); }
    finally { await decoder.release(); }
    if (store === undefined) {
      return pixelMap;
    }
    try {
      await store.putAsync(key, bytes);
      Log.audit(trace, '图片缓存保存', `有效图片已写入容量受限缓存；字节=${bytes.byteLength}；` +
        ImageLoader.identityNote(key, headers?.size ?? 0,
          CookieJar.header(url).length > 0, transform.length));
    } catch (error) {
      Log.audit(trace, '图片缓存跳过', '缓存未写入，图片已返回；下次重新下载');
    }
    return pixelMap;
  }

  /** Best-effort warm-up used by the reader; failures are logged, not thrown. */
  static async preload(url: string, headers?: Map<string, string>): Promise<void> {
    try {
      await ImageLoader.load(url, headers);
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      Log.warn('ImageLoader', `preload failed; URL omitted: ${message.replace(/https?:\/\/\S+/g, '[URL]')}`);
    }
  }

  static clearMemory(): void {
    ImageLoader.memory.clear();
    ImageLoader.logicalBindings.clear();
    for (const entry of ImageLoader.leaseCache.values()) {
      if (entry.consumers === 0) { ImageLoader.releasePixel(entry); }
    }
    ImageLoader.leaseCache.clear();
    ImageLoader.leaseBytes = 0;
  }
}
