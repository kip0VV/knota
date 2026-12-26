import Cocoa
import WebKit
setbuf(stdout,nil)
let application=NSApplication.shared
let domain="io.github.kip0vv.SimpleNotes.reading-library-resize-tests"
precondition(Bundle.main.bundleIdentifier == domain)
let defaults=UserDefaults.standard, manager=FileManager.default
let fixture=manager.temporaryDirectory.appendingPathComponent("ReadingLibraryResize-"+UUID().uuidString)
try manager.createDirectory(at:fixture,withIntermediateDirectories:true)
defaults.removePersistentDomain(forName:domain)
defer { defaults.removePersistentDomain(forName:domain); try? manager.removeItem(at:fixture) }
let note=fixture.appendingPathComponent("Длинный учебный роадмап.md")
let content=(0..<35).map { i in "## Этап \(i)\n\n" + (0..<3).map { j in "- Пункт \(i).\(j): длинное описание учебного материала, повторение теории, практические задания и условия самостоятельного выполнения проекта в конце этапа. Содержимое переносится на несколько строк при уменьшении доступной ширины." }.joined(separator:"\n") + "\n\n| Тема | Практика |\n| --- | --- |\n| Функции | Повторение и самостоятельные задачи |\n\n```python\nfor i in range(10):\n    print(i)\n```\n" }.joined(separator:"\n")
try content.write(to:note,atomically:true,encoding:.utf8)
defaults.set(fixture.path,forKey:"notesDirectory"); defaults.set(false,forKey:"startupShowHome"); defaults.set(false,forKey:"notificationsEnabled");defaults.set(true,forKey:"noteReadableWidth")
let app=NotesApp();app.pendingRegularWindow=true;app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
func spin(_ t:Double=0.1){RunLoop.current.run(until:Date().addingTimeInterval(t))}
let deadline=Date().addingTimeInterval(8)
while app.findNode(note,in:app.allNotes)==nil && Date()<deadline{spin()}
app.openNote(note); app.setNoteReading(true)
let ready=Date().addingTimeInterval(8)
while (!app.previewReady || app.lastPreviewPayload==nil) && Date()<ready {spin()}
let window=app.window!,ws=app.floatingWorkspace!,preview=app.preview!
func eval(_ script:String)->Any?{
 var done=false; var value:Any?; var failure:Error?
 preview.evaluateJavaScript(script){ v,e in value=v; failure=e; done=true }
 let until=Date().addingTimeInterval(4)
 while !done && Date()<until {spin(0.02)}
 precondition(done && failure==nil,"JS error: \(String(describing:failure))")
 return value
}
func descend(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap(descend)}
let toggle=window.titlebarAccessoryViewControllers.flatMap{descend($0.view)}.compactMap{$0 as? NSButton}.first{$0.identifier?.rawValue=="standardListToggle"}!
var checks=0
func check(_ value: @autoclosure ()->Bool,_ label:String){precondition(value(), "FAIL: "+label);checks+=1;print("PASS: "+label)}
func geometry()->[Double]{
  eval("(()=>{const b=document.body.getBoundingClientRect(),h=document.querySelectorAll('#body h2')[18];return [innerWidth,b.width,b.left,scrollY,h.getBoundingClientRect().top]})()") as! [Double]
}
for (width,readable,zoom) in [(1300.0,true,1.0),(960.0,true,1.0),(960.0,false,1.0),(1300.0,true,1.5)]{
 window.setContentSize(NSSize(width:width,height:750)); spin();ws.setSidebarVisible(true);spin()
 if app.readableNoteWidth != readable {app.toggleReadableNoteWidth();spin(0.6)}
 app.setNoteZoom(zoom);spin(0.6)
 _=eval("document.querySelectorAll('#body h2')[18].scrollIntoView({block:'start'});window.scrollBy(0,35);true");spin(0.3)
 let original=geometry(), initialFrame=window.frame, initialPanel=ws.main.frame, generation=app.previewRenderGeneration
 check(original[3]>2000 && abs(original[4])<100,"Fixture is scrolled to the requested internal section")
 for n in 1...3 {
   toggle.performClick(nil);spin(0.35)
   let hidden=geometry()
   print("CASE \(width) \(readable) \(zoom) HIDE \(n): \(original) -> \(hidden)")
   check(hidden[0]>original[0] && ws.sidebar.isHidden && window.frame==initialFrame,"Hide expands only reading viewport")
   check(abs(hidden[4]-original[4])<3,"Hide retains section in original scroll neighborhood")
   if abs(hidden[1]-original[1])<1 {check(abs(hidden[3]-original[3])<3,"Constant reading width keeps exact scroll offset")}
   toggle.performClick(nil);spin(0.35)
   let shown=geometry()
   print("CASE \(width) \(readable) \(zoom) SHOW \(n): \(shown)")
   check(abs(shown[0]-original[0])<1 && ws.main.frame==initialPanel && window.frame==initialFrame,"Show restores viewport geometry")
   check(abs(shown[4]-original[4])<3,"Repeated hide/show preserves section without cumulative drift")
   check(app.preview===preview && app.previewRenderGeneration==generation && app.mode.selectedSegment==1 && app.currentURL==note,"Same live Markdown preview, no rerender or navigation")
 }
}
// A body-only reflow after a viewport event must preserve position even when
// WebKit emits no second window.resize; exercise the observer at fixed width.
window.setContentSize(NSSize(width:1300,height:750));spin();ws.setSidebarVisible(false);spin()
app.setNoteZoom(1);spin(0.35)
_=eval("document.querySelectorAll('#body h2')[18].scrollIntoView({block:'start'});window.scrollBy(0,35);true");spin(0.3)
let beforeBody=geometry()
_=eval("document.body.style.maxWidth='580px';true");spin(0.35)
let afterBody=geometry()
check(abs(afterBody[1]-beforeBody[1])>100 && abs(afterBody[0]-beforeBody[0])<1,"Body reflow changes wrapping without changing native viewport")
check(abs(afterBody[4]-beforeBody[4])<3,"Body ResizeObserver preserves section when window resize is absent")
_=eval("document.body.style.maxWidth='';true");spin(0.35)
check(abs(geometry()[4]-beforeBody[4])<3,"Late body reflow restores the same section without cumulative drift")
// Specifically anchor a line within a wrapped paragraph/list, not just a
// section heading. After user scroll, a second toggle must track the new line.
window.setContentSize(NSSize(width:930,height:750)); spin(); ws.setSidebarVisible(true); spin()
app.setNoteZoom(1); spin(0.35)
_=eval("document.querySelectorAll('#body li')[55].scrollIntoView({block:'start'});window.scrollBy(0,22);true");spin(0.25)
let anchorOffset=eval("window.__checkedRange=captureNoteReadingAnchor().range;window.__checkedRange?.getBoundingClientRect().top??null") as? Double
check(anchorOffset != nil,"Actual wrapped text range is available")
toggle.performClick(nil);spin(0.3)
let offsetAfter=eval("window.__checkedRange.getBoundingClientRect().top") as! Double
check(abs(offsetAfter-anchorOffset!)<3,"Same wrapped text character stays on the same screen line")
_=eval("document.querySelectorAll('#body h2')[4].scrollIntoView({block:'start'});window.scrollBy(0,18);true");spin(0.25)
let newSection=eval("document.querySelectorAll('#body h2')[4].getBoundingClientRect().top") as! Double
let newScrollY=eval("scrollY") as! Double
print("SCROLL ELSEWHERE before: section=\(newSection), y=\(newScrollY)")
check(abs(newSection)<100,"Scroll elsewhere reaches requested section before another resize")
toggle.performClick(nil);spin(0.35)
let newSectionAfter=eval("document.querySelectorAll('#body h2')[4].getBoundingClientRect().top") as! Double
print("SCROLL ELSEWHERE after: section=\(newSectionAfter), y=\(eval("scrollY") ?? "nil")")
check(abs(newSectionAfter-newSection)<3,"Scrolling elsewhere establishes a new anchor; no snap to previous section")
// Force a body reflow and a distinct scroll in the same JavaScript turn,
// before the pending verification frame or scroll event can be delivered.
let pendingJump=eval("(() => {document.body.style.maxWidth='480px';noteReadingDidResize();const pending=noteReadingResizeFrame!==0;document.querySelectorAll('#body h2')[8].scrollIntoView({block:'start'});window.scrollBy(0,18);return [pending,document.querySelectorAll('#body h2')[8].getBoundingClientRect().top];})()") as! [Any]
check(pendingJump[0] as? Bool == true,"Geometry change has a pending resize verification before next scroll")
spin(0.35)
let jumpAfter=eval("document.querySelectorAll('#body h2')[8].getBoundingClientRect().top") as! Double
print("SCROLL DURING VERIFY: initial=\(pendingJump[1]), settled=\(jumpAfter)")
check(abs(jumpAfter-(pendingJump[1] as! Double))<3,"New programmatic scroll during pending verification retains its own section")
_=eval("document.body.style.maxWidth='';true");spin(0.35)
check(abs((eval("document.querySelectorAll('#body h2')[8].getBoundingClientRect().top") as! Double)-jumpAfter)<3,"Subsequent reflow anchors the newly requested section")
_=eval("window.scrollTo(0,0);true");spin(0.25);toggle.performClick(nil);spin(0.35)
check(abs(eval("scrollY") as! Double)<1,"At top, hiding library keeps reading at top")
// With the library overlay on narrow windows, viewport width never changes.
window.setContentSize(NSSize(width:640,height:650));spin();ws.setSidebarVisible(false);spin()
let before=geometry();toggle.performClick(nil);spin();toggle.performClick(nil);spin();let after=geometry()
check(abs(before[0]-after[0])<1 && abs(before[3]-after[3])<2,"Narrow library overlay does not resize or jump the preview")
check((try? String(contentsOf:note,encoding:.utf8))==content,"Markdown source remains unchanged")
// Measure a glyph (not just the containing heading) through fast geometry changes.
// Keep an independent durable path so that a destroyed live Range cannot fake a pass.
window.setContentSize(NSSize(width:1300,height:750)); spin(); ws.setSidebarVisible(false); spin()
app.setNoteZoom(1); app.setReadableNoteWidth(true); spin(0.35)
func snapshotReading(_ name:String) {
 guard let dest=ProcessInfo.processInfo.environment["KNOTA_READING_ARTIFACTS"] else { return }
 var done=false
 let cfg=WKSnapshotConfiguration(); cfg.afterScreenUpdates=true
 preview.takeSnapshot(with:cfg) { image,error in
   if let data=image?.tiffRepresentation,let rep=NSBitmapImageRep(data:data),let png=rep.representation(using:.png,properties:[:]) {
      try? png.write(to:URL(fileURLWithPath:dest).appendingPathComponent(name+".png"))
   }; done=true
 }
 let timeout=Date().addingTimeInterval(3); while !done && Date()<timeout { spin(0.02) }
}
func pinReadingGlyph() -> Double {
 _=eval("document.querySelectorAll('#body li')[55].scrollIntoView({block:'start'});scrollBy(0,20);true");spin(0.18)
 return eval("""
 (()=>{const a=captureNoteReadingAnchor(),r=a.range,n=r.startContainer,p=n.parentElement;
 window.__beforeNode=n;
 const ix=Array.from(document.querySelectorAll('#body li')).indexOf(p.closest('li')),off=r.startOffset;
 window.__glyphTop=()=>{const t=document.querySelectorAll('#body li')[ix].firstChild,q=document.createRange();q.setStart(t,off);q.setEnd(t,off+1);return q.getBoundingClientRect().top;};
 window.__probeSelection=()=>{const q=document.createRange();q.setStart(n,Math.min(n.length-8,off));q.setEnd(n,Math.min(n.length,off+6));getSelection().removeAllRanges();getSelection().addRange(q);return getSelection().toString()};
 return window.__glyphTop();})()
 """) as! Double
}
for (comfortable,width,scale) in [(true,1300.0,1.0),(false,1300.0,1.0),(true,960.0,1.5),(false,960.0,1.5)] {
 window.setContentSize(NSSize(width:width,height:750));spin()
 app.setNoteZoom(scale);spin(0.25)
 app.setReadableNoteWidth(comfortable);spin(0.24)
 let marker=pinReadingGlyph()
 _=eval("window.__trace=[];window.__traceID=0;window.__sample=()=>{__trace.push([innerWidth,__glyphTop(),scrollY]);__traceID=requestAnimationFrame(__sample)};window.__sample();true")
 for cycle in 0..<8 { ws.setSidebarVisible(cycle % 2 == 0);spin(0.012) }
 spin(0.32)
 let observed=eval("__glyphTop()") as! Double
 let frames=eval("cancelAnimationFrame(__traceID);__trace") as! [[Double]]
 print("TRACE frames=\(frames.count), sampled glyph extrema=\(frames.map{$0[1]}.min() ?? 0)...\(frames.map{$0[1]}.max() ?? 0), widths=\(Set(frames.map{$0[0]}).sorted())")
 print("PROBE rapid-8 width-mode=\(comfortable) y: \(marker) -> \(observed)")
 check(!frames.isEmpty && frames.allSatisfy{ abs($0[1]-marker)<3 } && abs(observed-marker)<3,
       "Rapid library changes retain the same glyph on sampled frames, not just at the end")
}
window.setContentSize(NSSize(width:1300,height:750));spin()
app.setNoteZoom(1);app.setReadableNoteWidth(true);spin(0.3)
let styleY=pinReadingGlyph(), selection=eval("__probeSelection()") as? String
check(!(selection ?? "").isEmpty,"Select real characters in a rendered list item")
snapshotReading("before-width-command")
app.setReadableNoteWidth(false);spin(0.35)
snapshotReading("after-width-command")
let styleAfter=eval("__glyphTop()") as! Double, same=eval("__beforeNode.isConnected") as! Bool,selected=eval("getSelection().toString()") as? String
print("PROBE width command persisted character y: \(styleY) -> \(styleAfter); stable text node=\(same); selection=\(selected==selection)")
check(abs(styleAfter-styleY)<3 && same && selection==selected,"Width command does not erase the DOM selection or move the reading glyph")

// Compare screenshots with the same window and *same* closed find bar.
app.setNoteFindExpanded(true,animated:false)
app.noteFindField.stringValue="описание"
app.updateNoteFind(reset:true,scroll:false);spin(0.1)
app.setReadableNoteWidth(true);spin(0.15);app.setReadableNoteWidth(false);spin(0.25)
check(eval("document.querySelector('[data-note-find=paint]')?.childElementCount > 0") as? Bool == true,
      "Active find still paints visible matching text after a style change")
check(eval("document.querySelector('#body h2')?.textContent === 'Этап 0' && getComputedStyle(document.getElementById('title')).display === 'none'") as? Bool == true,
      "Native chrome hides only generated document name, never an authored heading")
app.setNoteFindExpanded(false,animated:false)
let generationBeforeEdit=app.previewRenderGeneration
app.setNoteReading(false);spin(0.1)
check(window.firstResponder === app.editor,"Returning to edit restores TextKit focus")
let insertion=NSRange(location:(app.editor.string as NSString).length,length:0)
app.editor.insertText("\n\nКонтроль сохранения",replacementRange:insertion)
let revised=app.editor.string
app.editor.undoManager?.undo()
check(app.editor.string==content,"Editor undo restores source exactly after reader reflow")
app.editor.undoManager?.redo()
check(app.editor.string==revised && revised.hasSuffix("Контроль сохранения"),"Editor redo preserves user edits")
app.saveNote();spin(0.15)
app.setNoteReading(true);spin(0.35)
check(app.preview===preview && app.previewRenderGeneration>generationBeforeEdit && eval("document.getElementById('body').textContent.trimEnd().endsWith('Контроль сохранения')") as? Bool == true,
      "A changed source really rerenders; edit/read keeps the WKWebView")
check(abs((eval("__glyphTop()") as! Double)-styleAfter)<3,"Edit below the reading line preserves the prior semantic position on return")
check((try? String(contentsOf:note,encoding:.utf8))==revised,"Isolated Markdown save still round-trips exactly")

// Correction acceptance: repeated real native library toggles, not merely
// endpoint equality. Log real per-frame geometry and renderer counters.
let repeatDirectory = ProcessInfo.processInfo.environment["KNOTA_READING_REPEAT_ARTIFACTS"]
func recordTrace(_ value:Any?, _ name:String) {
 guard let dir=repeatDirectory, let value, JSONSerialization.isValidJSONObject(value),
   let bytes=try? JSONSerialization.data(withJSONObject:value,options:[]) else{return}
 try? bytes.write(to:URL(fileURLWithPath:dir).appendingPathComponent(name+".json"))
}
func checkRepeated(_ label: String, sample: [Double], reference: Double) {
  let drift=sample.map{abs($0-reference)}.max() ?? .infinity
  print("REPEAT \(label) sampled=\(sample.count) maxDelta=\(drift) final=\(sample.last ?? -9999)")
}
for (theme,comfortable,width,scale) in [("dark",true,1300.0,1.0),("dark",false,960.0,1.5),("light",true,960.0,1.0),("light",false,1300.0,1.0)] {
 let command=NSMenuItem();command.representedObject=theme;app.changeTheme(command)
 window.setContentSize(NSSize(width:width,height:750)); spin(0.1);ws.setSidebarVisible(true);spin(0.2)
 app.setNoteZoom(scale);app.setReadableNoteWidth(comfortable);spin(0.25)
 let glyph=pinReadingGlyph()
 let tracked=eval("window.__tracked=noteReadingAnchor.range?.cloneRange();window.__tracked?.getBoundingClientRect().top??null") as? Double
 check(tracked != nil && abs(tracked!)<70,"Retained DOM anchor is a visible line, not arbitrary offset")
 let name="\(theme)-\(comfortable ? "comfort":"full")-\(Int(width))-\(Int(scale*100))"
 let generation=app.previewRenderGeneration
 _=eval("""
 (()=>{window.__phase='initial';window.__repeat=[];
 window.__recordFrame=()=>{__repeat.push([performance.now(),__phase,innerWidth,innerHeight,scrollY,__glyphTop(),noteReadingResizeFrame!==0,noteReadingLayoutKey(),__tracked?.getBoundingClientRect().top??null]);window.__repeatRAF=requestAnimationFrame(__recordFrame)};__recordFrame();return true;})()
 """)
 for cycle in 1...10 {
  _=eval("window.__phase='hide-\(cycle)';true"); toggle.performClick(nil)
  spin(cycle==2 ? 0.55 : cycle%3==0 ? 0.02 : 0.13)
  if cycle==2 {
    print("CYCLE2 \(name) HIDE semantic glyph y=\(eval("__glyphTop()") ?? "nil")")
    snapshotReading("repeat-\(name)-cycle2-hide")
  }
  _=eval("window.__phase='show-\(cycle)';true");toggle.performClick(nil)
  spin(cycle==2 ? 0.55 : cycle%3==0 ? 0.02 : 0.13)
  if cycle==2 {
    print("CYCLE2 \(name) SHOW semantic glyph y=\(eval("__glyphTop()") ?? "nil")")
    snapshotReading("repeat-\(name)-cycle2-show")
  }
 }
 _=eval("window.__phase='late-idle';true");spin(0.7)
 let trace=eval("cancelAnimationFrame(__repeatRAF);__repeat") as! [[Any]]
 let samples=trace.compactMap{$0[5] as? Double}
 checkRepeated(name,sample:samples,reference:glyph)
 let retained=trace.compactMap{$0[8] as? Double}
 checkRepeated("owned-anchor-"+name,sample:retained,reference:tracked!)
 recordTrace(trace,"trace-\(name)")
 check(!retained.isEmpty && retained.allSatisfy{abs($0-tracked!)<3},"Actual retained line stays fixed on all repeated sampled frames: "+name)
 check(app.preview===preview && app.previewRenderGeneration==generation,"All 10 cycles retain source and WKWebView: "+name)
 // Late height of a replaced element above the viewport. The production CSP
 // disallows fetching images; synthetic img geometry isolates layout without
 // using an external or private image or relaxing the policy.
 _=eval("""
 (()=>{let img=document.createElement('img');img.id='late-fixture';img.width=120;img.height=12;document.getElementById('body').prepend(img);return true})()
 """)
 spin(0.2)
 let beforeImage=pinReadingGlyph()
 let retainedImage=eval("window.__tracked=noteReadingAnchor.range?.cloneRange();window.__tracked?.getBoundingClientRect().top??null") as? Double
 _=eval("window.__phase='grow';window.__repeat=[];__recordFrame();document.getElementById('late-fixture').height=580;true")
 spin(0.07);toggle.performClick(nil);spin(0.08)
 _=eval("window.__phase='shrink';document.getElementById('late-fixture').height=55;true")
 spin(0.45);toggle.performClick(nil);spin(0.45)
 let imageTrace=eval("cancelAnimationFrame(__repeatRAF);__repeat") as! [[Any]]
 checkRepeated("late-image-"+name,sample:imageTrace.compactMap{$0[5] as? Double},reference:beforeImage)
 recordTrace(imageTrace,"trace-image-\(name)")
 if let retainedImage {
   let positions=imageTrace.compactMap{$0[8] as? Double}
   checkRepeated("owned-late-image-"+name,sample:positions,reference:retainedImage)
   check(!positions.isEmpty && positions.allSatisfy{abs($0-retainedImage)<3},"Late authored element size and toggles keep exact retained glyph: "+name)
 }
 _=eval("document.getElementById('late-fixture').remove();true");spin(0.2)
}
// Reproduce a coalesced input/layout race with the exact production wheel
// listener and actual WebKit scroll. This dispatch models input ordering,
// not hardware trackpad interaction. The latest user viewport must win.
window.setContentSize(NSSize(width:960,height:750));spin();ws.setSidebarVisible(true);spin()
app.setNoteZoom(1);app.setReadableNoteWidth(true);spin(0.25)
_=eval("document.querySelectorAll('#body h2')[12].scrollIntoView();window.scrollBy(0,25);true");spin(0.2)
let race=eval("""
 (()=>{const before=scrollY;window.dispatchEvent(new WheelEvent('wheel',{deltaY:1100}));
 document.querySelectorAll('#body h2')[18].scrollIntoView({block:'start'});window.scrollBy(0,18);
 const intended=scrollY;document.body.style.maxWidth='420px';return [before,intended];})()
 """) as! [Double]
spin(0.65)
let raceY=eval("scrollY") as! Double
print("USER/LAYOUT RACE original=\(race[0]); requested=\(race[1]); settled=\(raceY)")
check(abs(raceY-race[1])<2 && abs(raceY-race[0])>100,"New user viewport wins a coalesced scroll/layout event; old anchor cannot roll back")
let newOwned=eval("window.__ownedAfterInput=noteReadingAnchor.range;__ownedAfterInput?.getBoundingClientRect().top??null") as? Double
check(newOwned != nil,"New user viewport captures a fresh semantic anchor")
_=eval("document.body.style.maxWidth='';true");spin(0.5)
check(abs((eval("__ownedAfterInput.getBoundingClientRect().top") as! Double)-newOwned!)<3,"Subsequent geometry preserves the new user-owned text rather than old section")

// An input intent without any real movement (wheel at a boundary, or
// coalesced no-op event) must not misclassify our own later scroll correction.
let still=eval("window.__stillOwned=noteReadingAnchor.range;__stillOwned?.getBoundingClientRect().top??null") as? Double
check(still != nil,"No-op input fixture has a real semantic glyph")
_=eval("window.dispatchEvent(new WheelEvent('wheel',{deltaY:0}));document.body.style.maxWidth='400px';true")
spin(0.35)
check(abs((eval("__stillOwned.getBoundingClientRect().top") as! Double)-still!)<3 && eval("noteReadingUserY===null") as? Bool == true,
      "Unfulfilled scroll intent cannot claim our geometry correction")
_=eval("document.body.style.maxWidth='';true");spin(0.35)
check(abs((eval("__stillOwned.getBoundingClientRect().top") as! Double)-still!)<3,"Subsequent resize retains same semantic line after no-op input")

// Real document/history routes, with a second synthetic note. No private note.
let secondID=UUID(), second=fixture.appendingPathComponent("Вторая тестовая заметка.md")
try NoteLinkIdentity.attach(secondID,to:content.replacingOccurrences(of:"Этап",with:"Раздел")).write(to:second,atomically:true,encoding:.utf8)
let mapStore=ConnectionsMapStore(root:fixture)
_ = try mapStore.create(name:"Тестовая карта")
app.refreshTree();spin(0.3)
_=eval("document.querySelectorAll('#body h2')[18].scrollIntoView({block:'start'});window.scrollBy(0,18);true");spin(0.2)
let mapTop=eval("document.querySelectorAll('#body h2')[18].getBoundingClientRect().top") as! Double
app.toggleBottomMap();spin(0.4)
check(abs((eval("document.querySelectorAll('#body h2')[18].getBoundingClientRect().top") as! Double)-mapTop)<3,"Opening bottom map keeps reading location")
check(app.openGraphDocument(secondID,library:app.root),"Exact graph target opens second test note")
spin(0.4)
check(app.currentURL?.lastPathComponent==second.lastPathComponent && eval("document.querySelector('#body h2')?.textContent") as? String=="Раздел 0","Document generation replaces old content, not old scroll")
_=eval("document.querySelectorAll('#body h2')[11].scrollIntoView({block:'start'});window.scrollBy(0,25);true");spin(0.18)
let secondTop=eval("document.querySelectorAll('#body h2')[11].getBoundingClientRect().top") as! Double
app.mapNavigateBack();spin(0.5)
check(app.currentURL?.lastPathComponent==note.lastPathComponent && abs((eval("document.querySelectorAll('#body h2')[18].getBoundingClientRect().top") as! Double)-mapTop)<3,"Map back restores original semantic location")
app.mapNavigateForward();spin(0.5)
check(app.currentURL?.lastPathComponent==second.lastPathComponent && abs((eval("document.querySelectorAll('#body h2')[11].getBoundingClientRect().top") as! Double)-secondTop)<3,"Map forward restores second semantic location")

// Optional live preview recording. These are sequential, real WKWebView
// snapshots during the interactions, not a reconstruction from before/after
// stills. The manifest keeps sample timestamps and input phases separately.
if let directory = ProcessInfo.processInfo.environment["KNOTA_READING_RECORD_DIR"] {
 let destination = URL(fileURLWithPath: directory, isDirectory: true)
 try manager.createDirectory(at: destination, withIntermediateDirectories: true)
 app.mapNavigateBack();spin(0.35);app.toggleBottomMap();spin(0.35)
 window.setContentSize(NSSize(width:960,height:750));spin()
 ws.setSidebarVisible(true);spin(0.25)
 app.setReadableNoteWidth(true);app.setNoteZoom(1);spin(0.25)
 _=eval("document.querySelectorAll('#body h2')[18].scrollIntoView({block:'start'});window.scrollBy(0,20);true");spin(0.25)
 let clock = ProcessInfo.processInfo.systemUptime
 var recording = true, capturing = false, number = 0
 var frames:[[String:Any]]=[], inputs:[[String:Any]]=[]
 func elapsed()->Double{ ProcessInfo.processInfo.systemUptime-clock }
 func mark(_ phase:String){inputs.append(["time":elapsed(),"phase":phase])}
 func captureNext(){
   guard recording && !capturing else {return}
   capturing=true;let started=elapsed()
   let cfg=WKSnapshotConfiguration();cfg.afterScreenUpdates=true;cfg.snapshotWidth=NSNumber(value:864)
   preview.takeSnapshot(with:cfg){ image,error in
     defer {
       capturing=false
       if recording {DispatchQueue.main.asyncAfter(deadline:.now()+0.035){captureNext()}}
     }
     guard let bytes=image?.tiffRepresentation,let rep=NSBitmapImageRep(data:bytes),
       let png=rep.representation(using:.png,properties:[:]) else{return}
     let name=String(format:"frame-%05d.png",number)
     guard (try? png.write(to:destination.appendingPathComponent(name))) != nil else{return}
     number+=1
     frames.append(["file":name,"start":started,"finish":elapsed(),"width":rep.pixelsWide,"height":rep.pixelsHigh])
   }
 }
 mark("initial");captureNext();spin(0.45)
 for cycle in 1...10 {
  mark("hide \(cycle)");toggle.performClick(nil);spin(cycle==2 ? 0.6:0.22)
  mark("show \(cycle)");toggle.performClick(nil);spin(cycle==2 ? 0.6:0.22)
 }
 mark("idle");spin(0.8);recording=false
 let end=Date().addingTimeInterval(3)
 while capturing && Date()<end{spin(0.02)}
 let manifest:[String:Any]=["kind":"live isolated WKWebView snapshots", "frames":frames,"inputs":inputs,"duration":elapsed()]
 try JSONSerialization.data(withJSONObject:manifest,options:[.prettyPrinted]).write(to:destination.appendingPathComponent("manifest.json"))
 print("Actual live reader capture: \(frames.count) sampled PNG frames, \(elapsed()) seconds")
}
// The user's actual movie revealed a DIFFERENT regression: a short note at
// the top had a horizontal one-frame overshoot (in both directions), not a
// lost vertical reading anchor. Measure the old backing pixels in the final
// native coordinate system, independent of how fast the async WK compositor
// responds on the CI machine. A valid final column alone cannot pass this.
let short = fixture.appendingPathComponent("Короткий тест.md")
let shortBody = "# Пробный заголовок\n\nНебольшой текст для измерения координат.\n\n- Первый пункт\n- Второй пункт\n"
try shortBody.write(to:short,atomically:true,encoding:.utf8)
app.refreshTree();spin(0.25)
if ws.bottomMapRequested { app.toggleBottomMap();spin(0.2) }
app.openNote(short);app.setNoteReading(false);spin(0.1);app.setNoteReading(true);spin(0.35)
func nativeReadingFrames() -> (pane:NSRect,web:NSRect) {
  (app.previewContainer.convert(app.previewContainer.bounds,to:nil),preview.convert(preview.bounds,to:nil))
}
func shortCSS() -> [Double] {
  eval("(()=>{const h=document.querySelector('#body h1').getBoundingClientRect(),b=document.body.getBoundingClientRect();return [h.left,b.width,innerWidth,scrollY]})()") as! [Double]
}
func expectedShortX(_ pane:NSRect,readable:Bool,zoom:Double)->Double {
  Double(pane.minX)+(readable ? max(0,(Double(pane.width)-808*zoom)/2) : 0)+24*zoom
}
var horizontalTrace:[[String:Any]]=[]
for (width,readable,zoom,cycles) in [(1300.0,true,1.0,10),(960.0,true,1.0,4),(1300.0,false,1.0,4),(1510.0,true,1.5,4),(1050.0,true,0.5,4)] {
  window.setContentSize(NSSize(width:width,height:750));spin(0.1)
  ws.setSidebarVisible(true);app.setReadableNoteWidth(readable);app.setNoteZoom(zoom);spin(0.3)
  let original=nativeReadingFrames(), initialWindow=window.frame, gen=app.previewRenderGeneration
  let label="\(Int(width)) \(readable ? "comfortable":"full") \(Int(zoom*100))%"
  check(abs(Double(original.web.minX)+shortCSS()[0]*zoom-expectedShortX(original.pane,readable:readable,zoom:zoom))<2,
    "Initial native and CSS reading-column alignment: "+label)
  var worstJump=0.0, worstFinal=0.0
  for i in 1...cycles {
    for showing in [false,true] {
      let before=nativeReadingFrames(), oldCSS=shortCSS()
      let oldX=Double(before.web.minX)+oldCSS[0]*zoom
      // The titlebar command synchronously commits the native panel geometry.
      // No JavaScript request/run-loop wait before reading that geometry.
      toggle.performClick(nil)
      let after=nativeReadingFrames(), expected=expectedShortX(after.pane,readable:readable,zoom:zoom)
      let backingX=Double(after.web.minX)+oldCSS[0]*zoom
      let overshoot=abs(backingX-expected)
      worstJump=max(worstJump,overshoot)
      spin(i%3==0 ? 0.035 : 0.13)
      let css=shortCSS(), finalX=Double(after.web.minX)+css[0]*zoom
      worstFinal=max(worstFinal,abs(finalX-expected))
      horizontalTrace.append(["width":width,"readable":readable,"zoom":zoom,"cycle":i,"show":showing,
        "oldX":oldX,"nativeOldBackingX":backingX,"finalX":finalX,"expectedX":expected,
        "paneX":Double(after.pane.minX),"paneWidth":Double(after.pane.width),"webX":Double(after.web.minX),"webWidth":Double(after.web.width)])
      print("HORIZONTAL \(label) cycle=\(i) \(showing ? "SHOW":"HIDE") old=\(oldX) staleBacking=\(backingX) final=\(finalX) expected=\(expected)")
      check(showing != ws.sidebar.isHidden && window.frame==initialWindow &&
        abs(after.web.maxX-after.pane.maxX)<1 && abs(css[3])<1,
        "Native target frame is immediate, right scroll gutter stays at pane edge, short note remains at top")
    }
  }
  check(worstJump<2 && worstFinal<2,
    "Old backing and next rendered frame share the final horizontal column (max \(worstJump)pt / \(worstFinal)pt): "+label)
  let now=nativeReadingFrames()
  check(abs(now.pane.minX-original.pane.minX)<1 && abs(now.pane.width-original.pane.width)<1 &&
    app.previewRenderGeneration==gen && app.preview===preview,
    "Repeated show restores the same pane, no Markdown reload: "+label)
}
recordTrace(horizontalTrace,"trace-horizontal-short")
check((try? String(contentsOf:short,encoding:.utf8))==shortBody,"Short note files remain unchanged")

// At broad widths the leading gutter is native; scrolling there must still
// use the same WebKit scrolling tree and leave its visible accent thumb at
// the panel's far right. Send only to the fixture, never the desktop stream.
app.openNote(note);app.setNoteReading(true)
app.setReadableNoteWidth(true);app.setNoteZoom(1)
window.setContentSize(NSSize(width:1300,height:750));ws.setSidebarVisible(false);spin(0.4)
_=eval("window.scrollTo(0,0);true");spin(0.15)
let gutter=nativeReadingFrames()
check(gutter.web.minX-gutter.pane.minX>30,"Wide note has a real native leading gutter")
if let cg=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-300,wheel2:0,wheel3:0) {
  cg.location=window.convertPoint(toScreen:NSPoint(x:gutter.pane.minX+10,y:gutter.pane.midY))
  if let event=NSEvent(cgEvent:cg) { app.previewContainer.scrollWheel(with:event) }
}
spin(0.35)
check((eval("scrollY") as? Double ?? 0)>0,"Wheel event arriving in native leading gutter scrolls actual WebKit content")
let thumb=eval("(()=>{const t=document.getElementById('note-scroll-thumb');return [t.hidden,innerWidth-t.getBoundingClientRect().right]})()") as! [Any]
check(thumb[0] as? Bool == false && abs(thumb[1] as! Double)<1,"Live accent thumb still occupies far-right edge")
window.orderOut(nil)
print("PASS ReadingLibraryResize: \(checks) focused checks")
