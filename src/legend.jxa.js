// A click-through panel that shows which session is on which Agent Key, laid out like the pad.
// Reads the state file the bridge writes, and quits when the bridge does.
ObjC.import('Cocoa');
ObjC.bindFunction('getppid', ['int', []]);

function run([path, corner]) {
  const app = $.NSApplication.sharedApplication;
  app.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
  const W = 168; const H = 24; const GAP = 4; const PAD = 8;
  const width = 4 * W + 3 * GAP + 2 * PAD; const height = 2 * H + GAP + 2 * PAD;
  const panel = $.NSPanel.alloc.initWithContentRectStyleMaskBackingDefer(
    $.NSMakeRect(0, 0, width, height), $.NSWindowStyleMaskBorderless | $.NSWindowStyleMaskNonactivatingPanel, $.NSBackingStoreBuffered, false);
  panel.level = $.NSStatusWindowLevel;
  panel.opaque = false;
  panel.backgroundColor = $.NSColor.colorWithWhiteAlpha(0.08, 0.88);
  panel.ignoresMouseEvents = true;
  panel.hidesOnDeactivate = false;
  panel.collectionBehavior = $.NSWindowCollectionBehaviorCanJoinAllSpaces | $.NSWindowCollectionBehaviorFullScreenAuxiliary;
  // Same places as on the pad: two keys between the dial and the stick, then a row of four.
  const cells = [[1, 1], [2, 1], [0, 0], [1, 0], [2, 0], [3, 0]].map(([col, row]) => {
    const add = (x, w) => {
      const field = $.NSTextField.labelWithString('');
      field.frame = $.NSMakeRect(PAD + col * (W + GAP) + x, PAD + row * (H + GAP), w, H - 4);
      field.lineBreakMode = $.NSLineBreakByTruncatingTail;
      panel.contentView.addSubview(field);
      return field;
    };
    return { dot: add(0, 16), name: add(16, W - 16) };
  });
  const color = (rgb, alpha) => $.NSColor.colorWithSRGBRedGreenBlueAlpha((rgb >> 16 & 255) / 255, (rgb >> 8 & 255) / 255, (rgb & 255) / 255, alpha);
  let last = null;
  while ($.getppid() !== 1) {
    const raw = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null));
    if (raw && raw !== last) {
      last = raw;
      const { visible, keys } = JSON.parse(raw);
      keys.forEach((key, i) => {
        const { dot, name } = cells[i];
        dot.stringValue = key ? '\u25CF' : '';
        name.stringValue = key ? `${key.pinned ? '\uD83D\uDCCC' : ''}${key.label}` : '';
        if (!key) return;
        dot.textColor = color(key.color, key.dim ? 0.35 : 1);
        name.textColor = color(0xffffff, key.onScreen ? 1 : 0.8);
        name.font = key.onScreen ? $.NSFont.boldSystemFontOfSize(12) : $.NSFont.systemFontOfSize(12);
      });
      if (visible) {
        const area = $.NSScreen.mainScreen.visibleFrame;
        const x = corner.endsWith('left') ? area.origin.x + 12 : area.origin.x + area.size.width - width - 12;
        const y = corner.startsWith('top') ? area.origin.y + area.size.height - height - 12 : area.origin.y + 12;
        panel.setFrameOrigin($.NSMakePoint(x, y));
        panel.orderFrontRegardless;
      } else panel.orderOut(null);
    }
    $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.1));
  }
}
