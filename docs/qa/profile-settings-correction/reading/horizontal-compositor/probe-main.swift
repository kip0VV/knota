import Cocoa
import WebKit
setbuf(stdout,nil)
let app=NSApplication.shared
app.setActivationPolicy(.prohibited)
let window=NSWindow(contentRect:NSRect(x:-5000,y:-5000,width:1500,height:650),styleMask:[.borderless],backing:.buffered,defer:false)
let host=NSView();window.contentView=host
window.orderBack(nil)
func spin(_ t:Double){RunLoop.current.run(until:Date().addingTimeInterval(t))}
func eval(_ wk:WKWebView,_ script:String)->Any?{
  var done=false; var value:Any?; var failure:Error?
  wk.evaluateJavaScript(script){ v,e in value=v; failure=e;done=true }
  let until=Date().addingTimeInterval(3)
  while !done && Date()<until {spin(0.01)}
  precondition(done && failure==nil,"WK JS error \(String(describing: failure))")
  return value
}
func headingX(_ wk:WKWebView)->Double{eval(wk,"document.querySelector('h1').getBoundingClientRect().left") as! Double}
func makeHTML(old:Bool,readable:Bool)->String{
  let rules=readable ? "max-width:760px;width:calc(100% - 48px);"+(old ? "margin-left:auto;margin-right:auto" : "") : ""
  return """
<!doctype html><meta name="viewport" content="width=device-width"><style>html{background:#191917;color:#eee}body{margin:24px;\(rules)}h1{font-size:28px}</style>
<h1>Probe heading</h1><p style="height:6000px">Long for wheel</p>
"""
}
func expected(_ f:NSRect,readable:Bool,zoom:Double)->Double{
  f.minX+(readable ? max(0,(f.width-808*zoom)/2) : 0)+24*zoom
}
func test(old:Bool,readable:Bool,zoom:Double){
  let pane=MarkdownPreviewContainer(frame:NSRect(x:295,y:20,width:860,height:580))
  host.addSubview(pane)
  let wk=WKWebView(frame:pane.bounds)
  if old {wk.autoresizingMask=[.width,.height];pane.addSubview(wk)}
  else{pane.installReader(wk,below:nil);pane.configureReader(readable:readable,zoom:zoom,background:NSColor.windowBackgroundColor)}
  wk.pageZoom=zoom
  wk.loadHTMLString(makeHTML(old:old,readable:readable),baseURL:nil)
  spin(0.8)
  var maxError=0.0
  for i in 1...4 {
    for showing in [false,true]{
      let beforeX=headingX(wk)
      let f=showing ? NSRect(x:295,y:20,width:860,height:580) : NSRect(x:19,y:20,width:1136,height:580)
      pane.frame=f
      pane.layoutSubtreeIfNeeded()
      let target=expected(f,readable:readable,zoom:zoom)
      let projected=f.minX+wk.frame.minX+beforeX*zoom
      spin(0.08)
      let final=f.minX+wk.frame.minX+headingX(wk)*zoom
      let err = abs(projected-target)
      maxError=max(maxError,err)
      precondition(abs(final-target)<1.5)
      print("\(old ? "BASE" : "FIX ") \(readable ? "comfort":"full") z=\(zoom) i=\(i) \(showing ? "SHOW":"HIDE") stale=\(String(format:"%.2f",projected)) rendered=\(String(format:"%.2f",final)) target=\(String(format:"%.2f",target)) err=\(String(format:"%.2f",err))")
    }
  }
  if old && readable && zoom==1 { precondition(maxError>100,"Expected stale centering overshoot") }
  else if !old {precondition(maxError<1.5,"Single native column translation invariant")}
  if !old && readable && zoom==1{
    pane.frame=NSRect(x:19,y:20,width:1136,height:580);spin(0.15)
    _=eval(wk,"window.scrollTo(0,0);function userMayScrollReading(){window.__intent=true}")
    if let cg=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-300,wheel2:0,wheel3:0){
      cg.location=window.convertPoint(toScreen:NSPoint(x:29,y:300))
      if let e=NSEvent(cgEvent:cg){pane.scrollWheel(with:e)}
    }
    spin(0.3)
    let wheel=eval(wk,"[scrollY,window.__intent]") as! [Any]
    print("GUTTER WHEEL",wheel)
    precondition((wheel[0] as! Double)>0 && wheel[1] as? Bool==true)
  }
  wk.removeFromSuperview();pane.removeFromSuperview()
}
test(old:true,readable:true,zoom:1)
test(old:false,readable:true,zoom:1)
test(old:false,readable:true,zoom:1.5)
test(old:false,readable:true,zoom:0.5)
test(old:false,readable:false,zoom:1)
window.orderOut(nil)
print("PASS: actual WebKit CSS + actual native view global geometry; offscreen, no physical desktop compositor recording")
