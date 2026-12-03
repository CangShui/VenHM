import { ConfigurationConstant } from '@kit.AbilityKit';
import { AppContext } from './AppContext';
import { Settings } from './Settings';
import { Log } from './Log';

export class AppAppearance {
  static current(): string {
    const value = Settings.getString('appearance', 'system');
    return value === 'light' || value === 'dark' ? value : 'system';
  }

  static apply(value: string): void {
    const mode = value === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
      value === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
        ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    AppContext.context.getApplicationContext().setColorMode(mode);
  }

  static async select(value: string): Promise<void> {
    const previous = AppAppearance.current();
    if (previous === value) { return; }
    const trace = `appearance-${Date.now()}`;
    Log.audit(trace, '更改外观', `模式=${value}`);
    AppAppearance.apply(value);
    try {
      await Settings.setString('appearance', value);
      Log.audit(trace, '外观已保存', '重启后保留本次选择');
    } catch (error) {
      AppAppearance.apply(previous);
      Log.audit(trace, '外观保存未完成', '恢复之前的模式');
      throw new Error('无法保存外观设置');
    }
  }
}
