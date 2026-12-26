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

window.orderOut(nil)
print("PASS ReadingLibraryResize: \(checks) focused checks")
