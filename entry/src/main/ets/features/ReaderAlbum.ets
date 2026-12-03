import { image } from '@kit.ImageKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { AppContext } from '../foundation/AppContext';
import { Log } from '../foundation/Log';
import { ImageLease } from '../network/ImageLoader';

/** Export the decoded page (including source transforms), not a screenshot or a second download. */
export class ReaderAlbum {
  static async save(lease: ImageLease, page: number, stillHere: () => boolean): Promise<boolean> {
    const title = `VenHM-${Date.now()}-p${page}`;
    const path = `${AppContext.cacheDir}/${title}.png`;
    try {
      try {
        const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try {
          const packer = image.createImagePacker();
          try { await packer.packToFile(lease.pixelMap, file.fd, { format: 'image/png', quality: 100 }); }
          finally { await packer.release(); }
        } finally { await fs.close(file); }
      } finally { lease.release(); }
      if (!stillHere()) { return false; }
      const helper = photoAccessHelper.getPhotoAccessHelper(AppContext.context);
      const config: photoAccessHelper.PhotoCreationConfig = {
        title: title, fileNameExtension: 'png', photoType: photoAccessHelper.PhotoType.IMAGE
      };
      const uris = await helper.showAssetsCreationDialog([fileUri.getUriFromPath(path)], [config]);
      if (uris.length === 0) { return false; }
      if (!uris[0].startsWith('file://')) { throw new Error('未获得相册写入地址'); }
      const dest = await fs.open(uris[0], fs.OpenMode.WRITE_ONLY);
      try { await fs.copyFile(path, dest.fd); }
      finally { await fs.close(dest); }
      return true;
    } finally {
      try { if (fs.accessSync(path)) { await fs.unlink(path); } }
      catch (error) { Log.warn('ReaderAlbum', '无法清理导出的临时图片'); }
    }
  }
}
