import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { GifData } from '../network/ImageLoader';
import { Log } from '../foundation/Log';

/** An on-screen page owns its GIF decoder. No prefetch or bitmap cache owns animation frames. */
export class ReaderGifPlayer {
  private epoch: number = 0;
  private timer: number = -1;
  private wake?: () => void;
  private frame?: image.PixelMap;
  private tail: Promise<void> = Promise.resolve();

  start(data: GifData, width: number, height: number, trace: string,
    display: (frame: image.PixelMap) => void): void {
    this.stop();
    const epoch = this.epoch;
    this.tail = this.tail.then(async (): Promise<void> => {
      if (epoch !== this.epoch) { return; }
      try { await this.play(data, width, height, epoch, trace, display); }
      catch (error) {
        Log.audit(trace, 'GIF 停止播放', '无法读取后续帧；保留已显示的图片，不重发网络请求');
      }
    });
  }

  stop(): void {
    this.epoch++;
    if (this.timer >= 0) { clearTimeout(this.timer); this.timer = -1; }
    this.wake?.();
    this.wake = undefined;
    const frame = this.frame;
    this.frame = undefined;
    frame?.release().catch((): void => { Log.warn('ReaderGifPlayer', '无法释放 GIF 帧'); });
  }

  private async play(data: GifData, width: number, height: number, epoch: number, trace: string,
    display: (frame: image.PixelMap) => void): Promise<void> {
    let file: fs.File | undefined;
    let source: image.ImageSource | undefined;
    try {
      if (data.bytes !== undefined) { source = image.createImageSource(data.bytes); }
      else {
        file = await fs.open(data.path, fs.OpenMode.READ_ONLY);
        if (epoch !== this.epoch) { return; }
        source = image.createImageSource(file.fd);
      }
      const delays = await source.getDelayTimeList();
      if (delays.length < 2 || epoch !== this.epoch) { return; }
      let loopCount = 1;
      try {
        const raw = (await source.getImageProperty(image.PropertyKey.GIF_LOOP_COUNT)).trim();
        const count = Number(raw);
        if (raw.length > 0 && Number.isInteger(count) && count >= 0) { loopCount = count; }
      } catch (error) { /* A GIF without loop metadata plays once. */ }
      if (epoch !== this.epoch) { return; }
      Log.audit(trace, 'GIF 开始播放', `共 ${delays.length} 帧；仅准备当前帧和下一帧`);
      // The normal image lease has already painted frame zero.
      let index = 0;
      let loops = 0;
      let shownAt = Date.now();
      while (epoch === this.epoch) {
        const next = (index + 1) % delays.length;
        if (next === 0 && ++loops === loopCount) { return; }
        const options: image.DecodingOptions = { index: next, desiredSize: { width: width, height: height } };
        const pending = await source.createPixelMap(options);
        const duration = Number.isFinite(delays[index]) && delays[index] > 0 ? Math.max(20, delays[index]) : 100;
        const wait = Math.max(0, duration - (Date.now() - shownAt));
        if (epoch === this.epoch && wait > 0) { await this.delay(wait); }
        if (epoch !== this.epoch) { await pending.release(); return; }
        const prior = this.frame;
        this.frame = pending;
        display(pending);
        prior?.release().catch((): void => { Log.warn('ReaderGifPlayer', '无法释放上一帧'); });
        index = next;
        shownAt = Date.now();
      }
    } finally {
      try { if (source !== undefined) { await source.release(); } }
      finally { if (file !== undefined) { await fs.close(file); } }
    }
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      this.wake = resolve;
      this.timer = setTimeout((): void => {
        this.timer = -1; this.wake = undefined; resolve();
      }, ms);
    });
  }
}
