import Cocoa

// QA-only launch protocol. The supervisor starts the bundle via
// LaunchServices and requires both exact process identity and a nonce-bound
// completion marker; an open(1) return code alone proves nothing.
@MainActor func qaRunNativeChecks(_ checks:@escaping @MainActor () throws->Void,
                                  count:@escaping @MainActor ()->Int) throws {
  let env=ProcessInfo.processInfo.environment
  let app=NSApplication.shared
  app.setActivationPolicy(.regular)
  guard let token=env["KNOTA_QA_LAUNCH_TOKEN"],
        let startedPath=env["KNOTA_QA_LAUNCH_STARTED"],
        let donePath=env["KNOTA_QA_LAUNCH_DONE"] else {
    app.finishLaunching()
    try checks()
    return
  }
  struct Marker:Codable {let token:String;let pid:Int32;let phase:String;let checks:Int}
  func marker(_ path:String,_ phase:String,_ count:Int) throws {
    try JSONEncoder().encode(Marker(token:token,pid:ProcessInfo.processInfo.processIdentifier,phase:phase,checks:count))
      .write(to:URL(fileURLWithPath:path),options:.atomic)
  }
  try marker(startedPath,"started",0)
  let activationDeadline=Date().addingTimeInterval(3)
  var asked=false
  // A run-loop Timer, NOT main DispatchQueue.async: the native scenarios
  // pump nested loops which must be able to dispatch main-queue completions
  // from the actual application, notably asynchronous library indexing.
  let timer=Timer(timeInterval:0.02,repeats:true) { timer in
    guard NSRunningApplication.current.isFinishedLaunching else{return}
    MainActor.assumeIsolated {
      if !asked {
        asked=true
        let accepted=NSRunningApplication.current.activate(options:[.activateAllWindows,.activateIgnoringOtherApps])
        app.activate(ignoringOtherApps:true)
        print("LS activation requested accepted=\(accepted)")
      }
      guard app.isActive || Date()>=activationDeadline else{return}
      timer.invalidate()
      do {
        print("LS native launch finished=\(NSRunningApplication.current.isFinishedLaunching), activationPolicy=\(app.activationPolicy().rawValue)")
        try checks()
        try marker(donePath,"passed",count())
        exit(0)
      } catch {
        print("FAIL: native LaunchServices QA error: \(error)")
        exit(1)
      }
    }
  }
  RunLoop.main.add(timer,forMode:.default)
  app.run()
  fatalError("QA event loop returned before completion marker")
}

/// Foreground requests may be denied by a valid but non-interactive GUI
/// session. Report exact non-identifying flags; only the real sheet/modal
/// assertions determine native UI success.
@MainActor func qaRequestPanelForeground(_ window:NSWindow,label:String) {
  let accepted=NSRunningApplication.current.activate(options:[.activateAllWindows,.activateIgnoringOtherApps])
  NSApp.activate(ignoringOtherApps:true);window.makeKeyAndOrderFront(nil)
  let deadline=Date().addingTimeInterval(3)
  func foreground()->Bool {NSApp.isActive && window.isKeyWindow &&
    NSWorkspace.shared.frontmostApplication?.processIdentifier==ProcessInfo.processInfo.processIdentifier}
  while !foreground() && Date()<deadline {
    if let event=NSApp.nextEvent(matching:.any,until:Date().addingTimeInterval(0.05),inMode:.default,dequeue:true) {
      NSApp.sendEvent(event)
    }
    RunLoop.current.run(until:Date().addingTimeInterval(0.01))
  }
  let session=CGSessionCopyCurrentDictionary() as? [String:Any]
  print("\(label) GUI SESSION available=\(session != nil), onConsole=\(String(describing:session?["kCGSSessionOnConsoleKey"])), loginDone=\(String(describing:session?["kCGSessionLoginDoneKey"])), screenLocked=\(String(describing:session?["CGSSessionScreenIsLocked"])), displayActive=\(CGDisplayIsActive(CGMainDisplayID())), finishedLaunching=\(NSRunningApplication.current.isFinishedLaunching), activationAccepted=\(accepted), active=\(NSApp.isActive), key=\(window.isKeyWindow), frontmostSelf=\(NSWorkspace.shared.frontmostApplication?.processIdentifier==ProcessInfo.processInfo.processIdentifier)")
}
