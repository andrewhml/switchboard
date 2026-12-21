// Prints the bundle ID of the app in front, once at the start and again on every change.
// It checks four times a second: app change notifications don't reach a script run by osascript.
ObjC.import('AppKit');
ObjC.bindFunction('getppid', ['int', []]);

function run() {
  let last = null;
  while ($.getppid() !== 1) {
    const id = ObjC.unwrap($.NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier);
    if (id && id !== last) {
      last = id;
      $.NSFileHandle.fileHandleWithStandardOutput.writeData($(`${id}\n`).dataUsingEncoding($.NSUTF8StringEncoding));
    }
    $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.25));
  }
}
