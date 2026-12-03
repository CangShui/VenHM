/** Breakpoints use the current app/pane width, not the physical device type. */
export class UiLayout {
  static wide(width: number): boolean { return width >= 840; }

  static coverColumns(width: number): number {
    if (width <= 0) { return 3; }
    return Math.max(2, Math.min(8, Math.floor((width - 20) / 110)));
  }

  static grid(columns: number): string {
    return new Array<string>(columns).fill('1fr').join(' ');
  }
}
