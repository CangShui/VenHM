import { hapTasks } from '@ohos/hvigor-ohos-plugin';
import { HvigorNode, HvigorPlugin } from '@ohos/hvigor';

function buildStamp(): string {
  const now = new Date();
  const pad = (value: number): string => String(value).padStart(2, '0');
  const offset = -now.getTimezoneOffset();
  const sign = offset >= 0 ? '+' : '-';
  const hours = pad(Math.floor(Math.abs(offset) / 60));
  const minutes = pad(Math.abs(offset) % 60);
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())} ` +
    `${pad(now.getHours())}:${pad(now.getMinutes())}:${pad(now.getSeconds())} ${sign}${hours}:${minutes}`;
}

/**
 * The generated BuildProfile.ets is produced before CompileArkTS. Inject the
 * wall-clock build time there so the About screen can identify the installed
 * build without reading the HAP or trusting install metadata.
 */
function buildStampPlugin(): HvigorPlugin {
  return {
    pluginId: 'venhm-build-stamp',
    apply(node: HvigorNode): void {
      node.afterNodeEvaluate((): void => {
        const wrapper: any = node.getTaskByName('default@CreateBuildProfile');
        const task: any = wrapper?.task;
        const fields: any = task?.buildProfileFields;
        if (fields !== undefined && fields !== null) {
          fields.BUILD_STAMP = buildStamp();
        }
      });
    }
  };
}

export default {
  system: hapTasks,
  plugins: [buildStampPlugin()]
}
