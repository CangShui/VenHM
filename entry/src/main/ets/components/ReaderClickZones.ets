/**
 * Reading-window interaction policy, independently implemented from the default
 * behavior documented in Luoyacheng/legado-E at 8b87c5aba4df91c39a3a0939a68a1180b9f2ee1c.
 * Reference: AppConfig.kt:38-46, ReadView.kt:132-146,393-445.
 * No Android source/UI assets are embedded. Coordinates are fractions of the
 * WHOLE visible reading viewport, not an individual picture or decoded bitmap.
 */
export class ReaderClickZones {
  // Left, right, top and bottom edges of the menu, in viewport fractions.
  static defaults(): number[] { return [0.33, 0.66, 0.33, 0.66]; }

  static restore(value: string): number[] {
    const edges = value.split(',').map((part: string) => Number(part));
    if (edges.length !== 4 || !edges.every((v: number) => Number.isFinite(v)) ||
      edges[0] < 0.1 || edges[1] > 0.9 || edges[2] < 0.1 || edges[3] > 0.9 ||
      edges[1] - edges[0] < 0.1499 || edges[3] - edges[2] < 0.1499) { return ReaderClickZones.defaults(); }
    return edges;
  }

  static drag(edges: number[], index: number, position: number): number[] {
    const next = edges.slice();
    const lower = index % 2 === 0;
    next[index] = Math.max(lower ? 0.1 : edges[index - 1] + 0.15,
      Math.min(lower ? edges[index + 1] - 0.15 : 0.9, position));
    return next;
  }

  static action(x: number, y: number, pageTurns: boolean, rtl: boolean, reverse: boolean,
    edges: number[] = ReaderClickZones.defaults()): string {
    if (!Number.isFinite(x) || !Number.isFinite(y) || x < 0 || y < 0 || x >= 1 || y >= 1) { return 'none'; }
    const column = x < edges[0] ? 0 : x < edges[1] ? 1 : 2;
    const row = y < edges[2] ? 0 : y < edges[3] ? 1 : 2;
    if (row === 1 && column === 1) { return 'menu'; }
    if (!pageTurns) { return 'none'; }
    // Mirror side columns for manga RTL without reversing the vertical center
    // column's top=previous/bottom=next affordance. Explicit reverse flips turns.
    const logicalColumn = rtl ? 2 - column : column;
    let next = logicalColumn === 2 || (logicalColumn === 1 && row === 2);
    if (reverse) { next = !next; }
    return next ? 'next' : 'previous';
  }
}

/** Single-contact tap arbitration leaves native swipe/pinch/double-tap intact. */
export class ReaderCanvasGesture {
  // Our comic reader keeps native double-tap zoom (unlike the reference's
  // text tap dispatcher), so wait beyond the normal 300ms double-tap interval.
  static readonly delayMs: number = 350;
  private down: boolean = false;
  private rejected: boolean = false;
  private startX: number = 0;
  private startY: number = 0;
  private started: number = 0;
  private lastUp: number = -10000;
  private lastX: number = 0;
  private lastY: number = 0;

  begin(x: number, y: number, time: number, count: number, doubleTapEnabled: boolean = true): void {
    const valid = Number.isFinite(x) && Number.isFinite(y) && Number.isFinite(time);
    const dx = x - this.lastX; const dy = y - this.lastY;
    const doubleTap = doubleTapEnabled && time >= this.lastUp && time - this.lastUp <= ReaderCanvasGesture.delayMs &&
      dx * dx + dy * dy < 60 * 60;
    this.down = valid;
    this.rejected = !valid || count !== 1 || doubleTap;
    this.startX = x; this.startY = y; this.started = time;
  }

  move(x: number, y: number, count: number): void {
    if (!this.down || count !== 1 || !Number.isFinite(x) || !Number.isFinite(y) ||
      Math.abs(x - this.startX) > 8 || Math.abs(y - this.startY) > 8) { this.rejected = true; }
  }

  end(x: number, y: number, time: number, remaining: number): boolean {
    this.move(x, y, 1);
    const isTap = this.down && !this.rejected && remaining === 0 && Number.isFinite(time) &&
      time >= this.started && time - this.started < 500;
    this.down = false;
    // Keep a recent completed contact even when rejected as tap2 so a rapid
    // third contact cannot resurrect the first delayed menu/page action.
    this.lastUp = time; this.lastX = x; this.lastY = y;
    return isTap;
  }

  get downX(): number { return this.startX; }
  get downY(): number { return this.startY; }
  canHold(): boolean { return this.down && !this.rejected; }

  cancel(): void { this.down = false; this.rejected = true; }
}
