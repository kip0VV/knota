import Cocoa
import WebKit

// This cache belongs to the actual WebKit surface, not the current workspace.
// A replacement/failed WebView must never inherit "already rendered" state.
private final class MarkdownReadingView: WKWebView {
  var submittedIdentity: String?
  var submittedText: String?
}

/// The native pane owns the reading column's horizontal origin. A WKWebView
/// renders/commits its new CSS viewport asynchronously; centering the same
/// column inside that page as well would show the previous pixels at the new
/// pane origin, then move them again on the next compositor frame.
/// Keep the document's left CSS margin fixed and put the view's left edge at
/// the final comfortable-column position in the *same native layout pass*.
/// Extend the web surface to the pane's right edge for the existing scroll
/// thumb and scrolling/selection in the entire trailing gutter.
final class MarkdownPreviewContainer: NSView {
  private static let contentWidth: CGFloat = 760
  private static let pageMargin: CGFloat = 24
  private weak var reader: WKWebView?
  private var comfortablyCentered = true
  private var readingScale: CGFloat = 1

  func installReader(_ view: WKWebView, below status: NSView?) {
    reader = view
    view.translatesAutoresizingMaskIntoConstraints = true
    view.autoresizingMask = []
    addSubview(view, positioned: .below, relativeTo: status)
    layoutReader()
  }

  func configureReader(readable: Bool, zoom: Double, background: NSColor) {
    comfortablyCentered = readable
    readingScale = CGFloat(zoom)
    wantsLayer = true
    layer?.backgroundColor = background.cgColor
    if let reader, reader.superview === self {
      if reader.pageZoom != zoom { reader.pageZoom = zoom }
      reader.underPageBackgroundColor = background
    }
    layoutReader()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    layoutReader()
  }

  override func layout() {
    super.layout()
    layoutReader()
  }

  private func layoutReader() {
    guard let reader, reader.superview === self else { return }
    let preferred = (Self.contentWidth + 2 * Self.pageMargin) * readingScale
    let inset = comfortablyCentered ? max(0, (bounds.width - preferred) / 2) : 0
    let frame = NSRect(x: bounds.minX + inset, y: bounds.minY,
      width: max(0, bounds.width - inset), height: bounds.height)
    if reader.frame != frame { reader.frame = frame }
  }

  // The leading blank gutter is now native rather than a portion of the page.
  // Forward real wheel events without changing their delta/momentum. A wheel
  // located outside the web view may not dispatch a DOM wheel event even
  // though the native scrolling tree handles it, so signal the existing
  // user-scroll ownership explicitly first.
  override func scrollWheel(with event: NSEvent) {
    guard let reader, reader.superview === self, !reader.isHidden else {
      super.scrollWheel(with: event); return
    }
    if event.scrollingDeltaY != 0 {
      reader.evaluateJavaScript("if(typeof userMayScrollReading==='function')userMayScrollReading();", completionHandler: nil)
    }
    reader.scrollWheel(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    guard let reader, reader.superview === self, !reader.isHidden else {
      super.mouseDown(with: event); return
    }
    window?.makeFirstResponder(reader)
    reader.evaluateJavaScript("window.getSelection()?.removeAllRanges();", completionHandler: nil)
  }
}

extension NotesApp {
  private var previewNoteIdentity: String { currentURL?.standardizedFileURL.path ?? "draft" }

  func restorePendingMapReadingPosition() {
    guard let pending = pendingMapReadingPosition, pending.identity == previewNoteIdentity,
      previewReady, mode.selectedSegment == 1, let view = preview else { return }
    let identity = (try? JSONSerialization.data(withJSONObject: [pending.identity])).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    let generation = previewRenderGeneration
    view.evaluateJavaScript("window.restoreMapReadingPosition(\(identity)[0], \(pending.position.json))") { [weak self] result, error in
      guard let self, self.preview === view, self.previewRenderGeneration == generation,
        error == nil, result as? Bool == true,
        self.pendingMapReadingPosition?.identity == pending.identity else { return }
      self.pendingMapReadingPosition = nil
    }
  }

  func jumpToReadingHeading(line: Int) {
    guard mode.selectedSegment == 1, line >= 0 else { return }
    pendingPreviewHeading = (line, previewNoteIdentity)
    renderMarkdown()
  }

  private func jumpInRenderedPreview() {
    guard let target = pendingPreviewHeading else { return }
    guard target.identity == previewNoteIdentity else { pendingPreviewHeading = nil; return }
    guard previewReady, mode.selectedSegment == 1, let view = preview else { return }
    let generation = previewRenderGeneration
    view.evaluateJavaScript("window.jumpToSourceHeading(\(target.line))") { [weak self] result, error in
      guard let self, error == nil, result as? Bool == true,
        self.preview === view, generation == self.previewRenderGeneration,
        self.pendingPreviewHeading?.identity == target.identity,
        self.pendingPreviewHeading?.line == target.line else { return }
      self.pendingPreviewHeading = nil
    }
  }
  func scheduleMarkdownRender() {
    previewRenderWork?.cancel()
    guard !profileAccessBlocked, mode.selectedSegment == 1 else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, !self.profileAccessBlocked, self.mode.selectedSegment == 1 else { return }
      self.renderMarkdown()
    }
    previewRenderWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
  }

  func updateMarkdownViewport() {
    previewContainer.configureReader(readable: readableNoteWidth, zoom: noteZoom,
      background: EditorStyle.color(editorBackgroundHex) ?? .textBackgroundColor)
  }

  func renderMarkdown(coverImmediately: Bool = false) {
    guard !profileAccessBlocked else { return }
    if preview == nil {
      previewReady = false
      lastPreviewPayload = nil
    }
    if preview == nil {
      guard let script = markdownScript,
        let katexURL = Bundle.main.url(forResource: "katex", withExtension: "js"),
        let mathURL = Bundle.main.url(forResource: "markdown-math", withExtension: "js"),
        let cssURL = Bundle.main.url(forResource: "katex", withExtension: "css"),
        let katex = try? String(contentsOf: katexURL, encoding: .utf8),
        let math = try? String(contentsOf: mathURL, encoding: .utf8),
        let findURL = Bundle.main.url(forResource: "note-find", withExtension: "js"),
        let findScript = try? String(contentsOf: findURL, encoding: .utf8),
        let mathCSS = try? String(contentsOf: cssURL, encoding: .utf8),
        let colorsURL = Bundle.main.url(forResource: "note-colors", withExtension: "js"),
        let colorsScript = try? String(contentsOf: colorsURL, encoding: .utf8),
        let colorsCSSURL = Bundle.main.url(forResource: "note-colors", withExtension: "css"),
        let colorsCSS = try? String(contentsOf: colorsCSSURL, encoding: .utf8)
      else {
        finishPreviewLoading(error: true)
        return
      }
      let configuration = WKWebViewConfiguration()
      configuration.userContentController.add(TaskToggleHandler(owner: self), name: "taskToggle")
      configuration.userContentController.add(MapReadingPositionHandler(owner: self), name: "mapReadingPosition")
      let webView = MarkdownReadingView(frame: .zero, configuration: configuration)
      webView.setValue(false, forKey: "drawsBackground")
      webView.navigationDelegate = self
      webView.allowedTouchTypes = [.indirect]
      previewContainer.installReader(webView,
        below: previewStatus.superview == nil ? nil : previewStatus)
      preview = webView
      updateMarkdownViewport()
      previewRenderGeneration += 1
      showPreviewLoading(immediately: true)
      let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; font-src data:"><style>
        \(mathCSS)
        \(colorsCSS)
        .katex-display{overflow-x:auto;overflow-y:hidden;padding:.25em 0}.katex{overflow-wrap:normal}.math-error{color:var(--note-accent);white-space:pre-wrap}
        body.reading-focus{padding-bottom:12px}
        body[data-native-title="true"]:not(.reading-focus)>#title{display:none}
        body[data-note-width="readable"]{max-width:760px;width:calc(100% - 48px)}
        html{scrollbar-width:none;overflow-anchor:none}html::-webkit-scrollbar{display:none}
        #note-scroll-thumb{position:fixed;right:0;top:2px;width:12px;z-index:10;touch-action:none;user-select:none;outline-offset:-1px}
        #note-scroll-thumb[hidden]{display:none}
        #note-scroll-thumb::after{content:'';position:absolute;right:3.5px;top:0;bottom:0;width:2.5px;border-radius:20px;background:var(--note-accent,#7383da);opacity:.55}
        #note-scroll-thumb.dragging::after{opacity:.85}
        @media screen{#body :is(.katex-display,pre,table)::-webkit-scrollbar{width:12px;height:12px;background:transparent}
        #body :is(.katex-display,pre,table)::-webkit-scrollbar-track,#body :is(.katex-display,pre,table)::-webkit-scrollbar-corner{background:transparent}
        #body :is(.katex-display,pre,table)::-webkit-scrollbar-button{display:none}
        #body :is(.katex-display,pre,table)::-webkit-scrollbar-thumb{background:var(--note-accent,#7383da);background:color-mix(in srgb,var(--note-accent,#7383da) 46%,transparent);border:4.75px solid transparent;background-clip:padding-box;border-radius:20px}
        #body :is(.katex-display,pre,table)::-webkit-scrollbar-thumb:active{background:var(--note-accent,#7383da);background:color-mix(in srgb,var(--note-accent,#7383da) 85%,transparent);background-clip:padding-box}}
        #title[hidden],#empty-note[hidden]{display:none}#empty-note{color:inherit;opacity:.72;font-size:.95em}#body :is(h1,h2,h3,h4,h5,h6){scroll-margin-top:12px}
        #body a[data-note-link-state="missing"],#body a[data-note-link-state="ambiguous"],#body a[data-note-link-state="invalid"]{text-decoration-line:underline;text-decoration-style:dashed;text-underline-offset:.18em;color:inherit}
        #body a[data-note-link-state="missing"]::after,#body a[data-note-link-state="ambiguous"]::after,#body a[data-note-link-state="invalid"]::after{content:" !";font-size:.75em;font-weight:600;color:inherit}
        #body a[data-note-link-state="checking"]{text-decoration-style:dotted;text-underline-offset:.18em}
        html{background:\(editorBackgroundHex);color-scheme:dark light}
        body{font:16px -apple-system,BlinkMacSystemFont,sans-serif;line-height:1.65;margin:24px;overflow-wrap:anywhere}h1,h2,h3{line-height:1.25}h1{font-size:28px}h2{font-size:23px}h3{font-size:19px}pre{padding:16px;background:rgba(128,128,128,.15);border-radius:8px;overflow:auto}code{font-family:ui-monospace,monospace;font-size:.9em}blockquote{border-left:3px solid #888;margin-left:0;padding-left:16px;color:#888}table{border-collapse:collapse;display:block;overflow:auto}th,td{border:1px solid #888;padding:7px 12px}a{color:var(--note-accent,#609bff)}.task-item{list-style:none}.task-item input{margin-left:-1.4em;margin-right:.45em;accent-color:var(--note-accent,#ff575f);cursor:pointer}.date{color:#888;font-size:12px}hr{border:0;border-top:1px solid #888}
        </style></head><body><h1 id="title"></h1><div class="date" id="date"></div><main id="body"></main><p id="empty-note" hidden>В этой заметке пока нет текста.</p><span id="note-link-status-missing" hidden>Заметка не найдена в текущей библиотеке</span><span id="note-link-status-ambiguous" hidden>Несколько заметок имеют этот идентификатор</span><span id="note-link-status-invalid" hidden>Некорректная ссылка на заметку</span><span id="note-link-status-checking" hidden>Статус ссылки пока недоступен</span><div id="note-scroll-thumb" role="scrollbar" aria-controls="body" aria-label="Прокрутка заметки" aria-orientation="vertical" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0" tabindex="0" hidden></div><script>\(script)
        \(katex)
        \(math)
        \(findScript)
        \(colorsScript)
        const parser=markdownit({html:false,linkify:true,breaks:true}).use(noteMath).use(noteColors);
        const noteScrollThumb=document.getElementById('note-scroll-thumb');
        let noteScrollFrame=0,noteScrollDrag=null;
        const noteScrollMetrics=()=>{
          const root=document.scrollingElement;
          const range=root.scrollHeight-root.clientHeight;
          const length=root.clientHeight-4;
          const height=Math.min(length-1,Math.max(24,length*root.clientHeight/root.scrollHeight));
          return {root,range,length,height,travel:length-height};
        };
        function updateNoteScroll(){
          noteScrollFrame=0;
          const {root,range,length,height,travel}=noteScrollMetrics();
          noteScrollThumb.hidden=range<=1||length<=12;
          if(noteScrollThumb.hidden)return;
          const position=Math.max(0,Math.min(1,root.scrollTop/range));
          noteScrollThumb.style.height=height+'px';
          noteScrollThumb.style.top=(2+travel*position)+'px';
          noteScrollThumb.setAttribute('aria-valuenow',String(Math.round(position*100)));
        }
        const scheduleNoteScroll=()=>{
          if(!noteScrollFrame)noteScrollFrame=requestAnimationFrame(updateNoteScroll);
        };
        // Preserve the actual visible text, not its old pixel scroll offset.
        // WebKit can rewrap hundreds of lines when the native library panel
        // changes the viewport. Keep a live DOM range across the resize event,
        // before the next paint, without rerendering Markdown or delaying UI.
        function noteReadingLayoutKey(){
          const root=document.scrollingElement,rect=document.body.getBoundingClientRect();
          return [root.clientWidth,root.clientHeight,root.scrollHeight,rect.width,rect.height].join(':');
        }
        let noteReadingLayout=noteReadingLayoutKey();
        let noteReadingAnchor=null,noteReadingRestoredY=null;
        let noteReadingResizeFrame=0,noteReadingEpoch=0,noteReadingCorrection=null;
        let noteReadingUserY=null;
        function cancelNoteReadingResize(){
          ++noteReadingEpoch;
          if(noteReadingResizeFrame)cancelAnimationFrame(noteReadingResizeFrame);
          noteReadingResizeFrame=0;noteReadingCorrection=null;
        }
        function noteReadingUserAdvanced(){
          return noteReadingUserY!==null&&
            Math.abs(document.scrollingElement.scrollTop-noteReadingUserY)>.5;
        }
        function captureNoteReadingAnchor(){
          const root=document.scrollingElement, body=document.getElementById('body');
          if(root.scrollTop<=1)return {top:true};
          const bounds=body.getBoundingClientRect();
          const xs=[bounds.left+Math.min(32,bounds.width/2),bounds.left+bounds.width/2];
          if(document.caretRangeFromPoint){
            // Anchor a character on the first visible line even inside a long
            // paragraph or code/list item. A DOM Range survives pure reflow.
            for(const y of [2,8,16,24,40,64])for(const x of xs){
              if(x<0||x>=root.clientWidth||y>=root.clientHeight)continue;
              const caret=document.caretRangeFromPoint(x,y);
              const node=caret?.startContainer;
              if(!node||node.nodeType!==Node.TEXT_NODE||!body.contains(node)||!node.length)continue;
              const start=Math.min(caret.startOffset,node.length-1);
              const range=document.createRange();range.setStart(node,start);range.setEnd(node,start+1);
              const rect=range.getBoundingClientRect();
              if(rect.height>0&&rect.bottom>0&&rect.top<root.clientHeight){
                return {range,offset:rect.top};
              }
            }
          }
          // Blank margins, tables or inline widgets may not expose a text
          // caret. Fall back to the first visible document block.
          const block=Array.from(body.children).find(e=>e.getBoundingClientRect().bottom>0);
          return block?{block,offset:block.getBoundingClientRect().top}:null;
        }
        function rememberNoteReadingAnchor(){
          cancelNoteReadingResize();noteReadingUserY=null;noteReadingLayout=noteReadingLayoutKey();
          noteReadingAnchor=captureNoteReadingAnchor();noteReadingRestoredY=null;
          if(renderedIdentity)window.webkit.messageHandlers.mapReadingPosition.postMessage(storedReadingPosition(noteReadingAnchor));
        }
        // Keep a character path for real content reloads/navigation; a live DOM
        // Range remains the authority for geometry changes on the same document.
        function storedReadingPosition(anchor){
          const body=document.getElementById('body');
          let node=anchor?.range?.startContainer??anchor?.block, path=[];
          while(node&&node!==body){
            const parent=node.parentNode;if(!parent){path=[];break;}
            path.unshift(Array.prototype.indexOf.call(parent.childNodes,node));node=parent;
          }
          if(node!==body)path=[];
          const position={identity:renderedIdentity,y:document.scrollingElement.scrollTop,path,
            offset:anchor?.offset??0};
          if(anchor?.range)position.character=anchor.range.startOffset;
          return position;
        }
        function restoreNoteReadingAnchor(){
          const root=document.scrollingElement, anchor=noteReadingAnchor;
          if(!anchor)return;
          if(anchor.top){if(root.scrollTop!==0)root.scrollTop=0;noteReadingRestoredY=root.scrollTop;return;}
          const rect=anchor.range?.startContainer.isConnected?anchor.range.getBoundingClientRect():
            anchor.block?.isConnected?anchor.block.getBoundingClientRect():null;
          if(!rect)return;
          if(Math.abs(rect.top-anchor.offset)>.25)root.scrollTop+=rect.top-anchor.offset;
          noteReadingRestoredY=root.scrollTop;
        }
        // A new user/compositor scroll owns its position, even when WebKit has
        // not yet delivered the scroll event. Do not replay an older range.
        function settleNoteReadingOffset(){
          if(noteReadingUserAdvanced()){rememberNoteReadingAnchor();return;}
          const root=document.scrollingElement,c=noteReadingCorrection,y=root.scrollTop;
          if(c&&c.layout===noteReadingLayout&&c.identity===renderedIdentity&&c.generation===renderedGeneration){
            if(Math.abs(y-c.after)<1)return;
            // A native scrolling-tree callback can replay the previous pixel
            // offset during this exact reflow. Correct that observed old
            // offset once, never a repeated rAF loop or a newer user scroll.
            if(!c.replayed&&Math.abs(c.before-c.after)>1&&Math.abs(y-c.before)<1){
              c.replayed=true;restoreNoteReadingAnchor();c.after=root.scrollTop;return;
            }
          }
          if(noteReadingRestoredY!==null&&Math.abs(y-noteReadingRestoredY)<1)return;
          rememberNoteReadingAnchor();
        }
        function verifyNoteReadingResize(epoch){
          if(epoch!==noteReadingEpoch)return;
          noteReadingResizeFrame=0;
          if(noteReadingLayoutKey()!==noteReadingLayout){noteReadingDidResize();return;}
          settleNoteReadingOffset();scheduleNoteScroll();
        }
        function noteReadingDidResize(){
          const layout=noteReadingLayoutKey();
          if(layout!==noteReadingLayout){
            // Scroll and resize events may be coalesced in the same frame.
            // If input has actually moved the viewport, accept its current
            // position rather than restoring the section from before input.
            if(noteReadingUserAdvanced()){rememberNoteReadingAnchor();scheduleNoteScroll();return;}
            // A wheel/key at a boundary may have produced no scroll. Consume
            // that unfulfilled signal before our correction changes Y; never
            // mistake our own correction for subsequent user advancement.
            noteReadingUserY=null;
            cancelNoteReadingResize();noteReadingLayout=layout;
            const root=document.scrollingElement,before=root.scrollTop;
            restoreNoteReadingAnchor();
            noteReadingCorrection={layout,identity:renderedIdentity,generation:renderedGeneration,
              before,after:root.scrollTop,replayed:false};
            const epoch=noteReadingEpoch;
            noteReadingResizeFrame=requestAnimationFrame(()=>verifyNoteReadingResize(epoch));
          }
          scheduleNoteScroll();
        }
        function userMayScrollReading(){
          // The scroll signal precedes the asynchronous native scrolling tree.
          // Cancel an older geometry correction immediately. If multiple
          // input events arrive before scroll, retain the first unobserved Y.
          if(noteReadingUserAdvanced()&&noteReadingLayoutKey()===noteReadingLayout)rememberNoteReadingAnchor();
          cancelNoteReadingResize();
          noteReadingLayout=noteReadingLayoutKey();noteReadingRestoredY=null;
          if(noteReadingUserY===null)noteReadingUserY=document.scrollingElement.scrollTop;
        }
        window.addEventListener('wheel',userMayScrollReading,{passive:true});
        window.addEventListener('touchstart',userMayScrollReading,{passive:true});
        window.addEventListener('keydown',event=>{
          if(['ArrowUp','ArrowDown','PageUp','PageDown','Home','End',' '].includes(event.key))userMayScrollReading();
        });
        window.addEventListener('scroll',()=>{
          if(noteReadingLayoutKey()!==noteReadingLayout){noteReadingDidResize();return;}
          settleNoteReadingOffset();scheduleNoteScroll();
        },{passive:true});
        window.addEventListener('resize',noteReadingDidResize,{passive:true});
        if(window.ResizeObserver){
          const watch=new ResizeObserver(noteReadingDidResize);
          watch.observe(document.documentElement);watch.observe(document.body);
        }
        // Authored element size mutations (including explicit image sizes)
        // are observable before a new frame's layout. Intrinsic image load
        // and ordinary view geometry still use ResizeObserver. Register once,
        // never on each render, and don't observe find/scroll overlay paint.
        const readingBody=document.getElementById('body');
        if(window.MutationObserver){
          const watch=new MutationObserver(noteReadingDidResize);
          watch.observe(readingBody,{subtree:true,childList:true,attributes:true,
            attributeFilter:['width','height','style','hidden','src']});
        }
        readingBody.addEventListener('load',noteReadingDidResize,true);
        readingBody.addEventListener('error',noteReadingDidResize,true);
        noteScrollThumb.addEventListener('pointerdown',event=>{
          if(event.button!==0)return;
          const {root,range,travel}=noteScrollMetrics();
          if(range<=0||travel<=0)return;
          event.preventDefault();userMayScrollReading();
          noteScrollThumb.setPointerCapture(event.pointerId);
          noteScrollDrag={id:event.pointerId,y:event.clientY,start:root.scrollTop,range,travel};
          noteScrollThumb.classList.add('dragging');
        });
        noteScrollThumb.addEventListener('pointermove',event=>{
          if(noteScrollDrag?.id!==event.pointerId)return;
          userMayScrollReading();
          document.scrollingElement.scrollTop=noteScrollDrag.start+(event.clientY-noteScrollDrag.y)*noteScrollDrag.range/noteScrollDrag.travel;
        });
        const endNoteScrollDrag=event=>{
          if(noteScrollDrag?.id!==event.pointerId)return;
          noteScrollDrag=null;
          noteScrollThumb.classList.remove('dragging');
        };
        for(const name of ['pointerup','pointercancel','lostpointercapture'])noteScrollThumb.addEventListener(name,endNoteScrollDrag);
        noteScrollThumb.addEventListener('keydown',event=>{
          const {root,range}=noteScrollMetrics();
          const keys={ArrowUp:root.scrollTop-40,ArrowDown:root.scrollTop+40,
            PageUp:root.scrollTop-root.clientHeight,PageDown:root.scrollTop+root.clientHeight,Home:0,End:range};
          if(!Object.prototype.hasOwnProperty.call(keys,event.key))return;
          event.preventDefault();
          root.scrollTop=keys[event.key];
        });
        let renderedIdentity,renderedGeneration,renderedText,renderedRevision;
        let authoredNoteLinkAttributes=new WeakMap();
        window.collectRenderedNoteLinks=generation=>{
          if(generation!==renderedGeneration)return [];
          return Array.from(new Set(Array.from(document.querySelectorAll('#body a[href]'),a=>a.getAttribute('href'))));
        };
        window.updateRenderedNoteLinks=(generation,states)=>{
          if(generation!==renderedGeneration)return false;
          document.querySelectorAll('#body a[href]').forEach(anchor=>{
            const href=anchor.getAttribute('href');
            const state=Object.prototype.hasOwnProperty.call(states,href)?states[href]:null;
            const hint=state&&document.getElementById('note-link-status-'+state);
            let original=authoredNoteLinkAttributes.get(anchor);
            if(!original){
              if(!hint)return;
              original={title:anchor.getAttribute('title'),description:anchor.getAttribute('aria-describedby')};
              authoredNoteLinkAttributes.set(anchor,original);
            }
            const restore=(name,value)=>value==null?anchor.removeAttribute(name):anchor.setAttribute(name,value);
            if(hint){
              anchor.dataset.noteLinkState=state;
              anchor.setAttribute('title',[original.title,hint.textContent].filter(Boolean).join(' — '));
              anchor.setAttribute('aria-describedby',[original.description,hint.id].filter(Boolean).join(' '));
            }else{
              delete anchor.dataset.noteLinkState;
              restore('title',original.title);
              restore('aria-describedby',original.description);
            }
          });
          return true;
        };
        window.jumpToSourceHeading=line=>{
          const target=document.querySelector('#body [data-source-heading="'+line+'"]');
          if(!target)return false;
          target.scrollIntoView({block:'start',behavior:'instant'});rememberNoteReadingAnchor();
          return true;
        };
        function applyStoredReadingPosition(position){
          if(!position||!Number.isFinite(position.y))return;
          const root=document.scrollingElement, body=document.getElementById('body');
          let node=body;
          for(const index of (Array.isArray(position.path)?position.path:[])){
            node=node?.childNodes[index];if(!node)break;
          }
          let rect=null;
          if(node&&node!==body){
            if(node.nodeType===Node.TEXT_NODE&&Number.isInteger(position.character)&&node.length){
              const offset=Math.min(position.character,node.length-1), range=document.createRange();
              range.setStart(node,offset);range.setEnd(node,offset+1);rect=range.getBoundingClientRect();
            }else if(node.nodeType===Node.ELEMENT_NODE){rect=node.getBoundingClientRect();}
          }
          if(rect&&rect.height>0&&Number.isFinite(position.offset)){
            root.scrollTop+=rect.top-position.offset;
          }else root.scrollTop=Math.max(0,position.y);
        }
        window.restoreMapReadingPosition=(identity,position)=>{
          if(identity!==renderedIdentity||!position)return false;
          applyStoredReadingPosition(position);rememberNoteReadingAnchor();return true;
        };
        function updatePreviewTitle(title, name){
          const first=document.getElementById('body').firstElementChild;
          const norm=value=>value.trim().normalize('NFC').toLowerCase();
          title.hidden=!name.trim()||Boolean(first&&first.tagName.match(/^H[1-6]$/)&&norm(first.textContent)===norm(name));
        }
        window.renderNote=(note,theme,revision,generation,restorePosition,style)=>{
          const sameDocument=renderedIdentity===note[3],sameBody=sameDocument&&renderedText===note[0];
          if(sameDocument&&noteReadingUserAdvanced())rememberNoteReadingAnchor();
          // Read the glyph BEFORE applying CSS: a changed width reflows the
          // old page synchronously. An in-flight resize already owns its Range.
          const anchor=!sameDocument?null:noteReadingResizeFrame||noteReadingLayoutKey()!==noteReadingLayout
            ?noteReadingAnchor:captureNoteReadingAnchor();
          const saved=!sameBody&&sameDocument?storedReadingPosition(anchor):null;
          // A render generation supersedes callbacks from an older geometry,
          // even if the body and its live Range are deliberately reused.
          cancelNoteReadingResize();
          renderedGeneration=generation;renderedRevision=revision;
          const html=document.documentElement,page=document.body;
          html.style.colorScheme=theme; html.dataset.noteTheme=theme;
          html.style.setProperty('--note-accent',style.accent);
          page.style.fontFamily=style.font;page.style.fontSize=style.size+'px';
          html.style.backgroundColor=style.background;page.style.backgroundColor=style.background;
          page.style.color=style.foreground;page.dataset.noteWidth=style.readableWidth?'readable':'full';
          page.dataset.nativeTitle=String(style.nativeTitle);
          const title=document.getElementById('title'),date=document.getElementById('date');
          if(title.textContent!==note[1])title.textContent=note[1];
          if(date.textContent!==note[2])date.textContent=note[2];
          if(sameBody){
            // Preserve authored nodes, DOM selection and find ranges, including
            // when only the user's width, font, metadata or theme has changed.
            updatePreviewTitle(title,note[1]);
            if(restorePosition){applyStoredReadingPosition(restorePosition);rememberNoteReadingAnchor();}
            else {noteReadingAnchor=anchor;noteReadingDidResize();}
            scheduleNoteScroll();return;
          }
          authoredNoteLinkAttributes=new WeakMap();
          renderedText=undefined;
          const tokens=parser.parse(note[0],{});
          for(let i=0;i<tokens.length;i++){
            if(tokens[i].type==='heading_open'&&tokens[i].map)tokens[i].attrSet('data-source-heading',String(tokens[i].map[0]));
            if(tokens[i].type!=='list_item_open')continue;
            const inline=tokens[i+2];
            if(!inline||inline.type!=='inline'||!inline.children)continue;
            const first=inline.children[0];
            if(!first||first.type!=='text')continue;
            const match=inline.content.match(/^\\[([ xX])\\](?:\\s+|$)/);
            if(!match)continue;
            const line=tokens[i].map[0];
            first.content=first.content.slice(match[0].length);
            inline.children.unshift({type:'html_inline',content:'<input type="checkbox" data-line="'+line+'"'+(match[1].toLowerCase()==='x'?' checked':'')+'>'});
            tokens[i].attrJoin('class','task-item');
          }
          const body=document.getElementById('body');
          clearNoteFindPaint();
          body.innerHTML=parser.renderer.render(tokens,parser.options,{});
          document.getElementById('empty-note').hidden=Boolean(note[0].trim());
          renderedIdentity=note[3];
          updatePreviewTitle(title,note[1]);
          if(restorePosition||saved)applyStoredReadingPosition(restorePosition??saved);else window.scrollTo(0,0);
          rememberNoteReadingAnchor();
          scheduleNoteScroll();
          document.querySelectorAll('#body a[href^="#"]').forEach(link=>{
            link.addEventListener('click',event=>{
              event.preventDefault();
              let id;
              try { id=decodeURIComponent(link.getAttribute('href').slice(1)).normalize('NFC'); }
              catch (_) { return; }
              const target=document.getElementById(id);
              if(target){target.scrollIntoView({block:'start'});rememberNoteReadingAnchor();}
            });
          });
          document.querySelectorAll('input[data-line]').forEach(input=>{
            input.setAttribute('aria-label',input.parentElement.textContent.trim());
            input.addEventListener('change',()=>{
              if(!input.isConnected||note[3]!==renderedIdentity)return;
              window.webkit.messageHandlers.taskToggle.postMessage({line:Number(input.dataset.line),checked:input.checked,revision:renderedRevision});
            });
          });
          renderedText=note[0];
        };

        </script></body></html>
        """
      webView.loadHTMLString(html, baseURL: nil)
    }
    updateMarkdownViewport()
    guard previewReady else { return }
    updateReadingFocusStyle()
    do {
      let source = editor.string
      let data = try JSONSerialization.data(withJSONObject: [
        source, titleField.stringValue,
        showDates ? noteDate : "", previewNoteIdentity,
      ])
      let json = String(decoding: data, as: UTF8.self).replacingOccurrences(
        of: "<", with: "\\u003c")
      let theme =
        (NSApp.appearance ?? window.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua])
          == .darkAqua ? "dark" : "light"
      let styleValues: [String: Any] = [
        // Only generated links, task controls and the scroll thumb use the UI
        // accent. Explicitly authored text/background colors stay independent.
        "accent": ModernPalette.cssAccent(inDark: theme == "dark",
          background: EditorStyle.color(editorBackgroundHex) ?? .textBackgroundColor),
        "font": editorStyle?.fontName ?? "-apple-system",
        "size": editorStyle?.fontSize ?? 16,
        "readableWidth": readableNoteWidth,
        "nativeTitle": !quickMode && floatingWorkspace?.standardLayout == true,
        "background": editorBackgroundHex,
        "foreground": editorForegroundHex,
      ]
      // Dictionary iteration order is not stable between constructions. The JSON
      // participates in the cache key, so identical styles need identical bytes.
      let styleData = try JSONSerialization.data(withJSONObject: styleValues, options: [.sortedKeys])
      let styleJSON = String(decoding: styleData, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
      let contentKey = styleJSON + json + theme + (currentURL?.path ?? "draft")
      guard contentKey != lastPreviewPayload else {
        restorePendingMapReadingPosition()
        jumpInRenderedPreview()
        refreshLinkAvailability()
        return
      }
      lastPreviewPayload = contentKey
      previewRenderGeneration += 1
      let generation = previewRenderGeneration
      let reader = preview as? MarkdownReadingView
      if reader?.submittedIdentity != previewNoteIdentity || reader?.submittedText != source {
        showPreviewLoading(immediately: coverImmediately)
      }
      reader?.submittedIdentity = previewNoteIdentity
      reader?.submittedText = source
      if !updatingTask || previewRevision.isEmpty { previewRevision = UUID().uuidString }
      let restorePosition = pendingMapReadingPosition.flatMap { $0.identity == previewNoteIdentity ? $0.position : nil }
      let restoreArgument = restorePosition?.json ?? "null"
      let payload = "window.renderNote(\(json), '\(theme)', '\(previewRevision)', \(generation), \(restoreArgument), \(styleJSON))"
      let renderingView = preview
      renderingView?.evaluateJavaScript(payload) { [weak self] _, error in
        guard let self = self, generation == self.previewRenderGeneration,
          self.preview === renderingView else { return }
        if let error = error {
          print("Preview JS error: \(error)")
          // Retry this payload on the next update, without destroying the WebView.
          if self.lastPreviewPayload == contentKey {
            self.lastPreviewPayload = nil
            (renderingView as? MarkdownReadingView)?.submittedText = nil
          }
          self.finishPreviewLoading(error: true)
        } else {
          self.previewRecoveryAttempts = 0
          if restorePosition != nil, self.pendingMapReadingPosition?.identity == self.previewNoteIdentity {
            self.pendingMapReadingPosition = nil
          }
          self.restorePendingMapReadingPosition()
          self.updateNoteFind()
          self.jumpInRenderedPreview()
          self.refreshLinkAvailability()
          if let renderingView = renderingView {
            self.finishRenderedPreview(generation: generation, in: renderingView)
          }
        }
      }
    } catch { showError(error.localizedDescription) }
  }

  /// Repaint actual anchors against the latest immutable graph without
  /// rebuilding Markdown, losing scroll/selection, or writing to the note.
  func refreshLinkAvailability() {
    guard previewReady, mode.selectedSegment == 1, let view = preview else { return }
    previewLinkAvailabilityGeneration += 1
    let request = previewLinkAvailabilityGeneration
    let render = previewRenderGeneration
    let library = root.standardizedFileURL
    view.evaluateJavaScript("window.collectRenderedNoteLinks(\(render))") { [weak self, weak view] result, error in
      guard let self, let view, error == nil, self.preview === view,
            self.previewLinkAvailabilityGeneration == request,
            self.previewRenderGeneration == render, self.mode.selectedSegment == 1,
            self.root.standardizedFileURL == library,
            let hrefs = result as? [String] else { return }
      let graph = self.noteLinkGraph.flatMap { $0.root == library ? $0 : nil }
      var states: [String: String] = [:]
      for href in hrefs {
        guard let url = URL(string: href) else {
          if href.lowercased().hasPrefix("simplenotes://note-id?") { states[href] = "invalid" }
          continue
        }
        if let id = NoteLinkIdentity.id(from: url) {
          if let graph {
            if graph.ambiguousIDs.contains(id) { states[href] = "ambiguous" }
            else if graph.resolve(id: id) == nil { states[href] = "missing" }
          } else { states[href] = "checking" }
        } else if url.scheme?.lowercased() == "simplenotes", url.host?.lowercased() == "note-id" {
          states[href] = "invalid"
        }
      }
      guard let data = try? JSONSerialization.data(withJSONObject: states, options: [.sortedKeys]) else { return }
      let json = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
      view.evaluateJavaScript("window.updateRenderedNoteLinks(\(render),\(json))", completionHandler: nil)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard webView === preview, let url = action.request.url else {
      decisionHandler(.cancel)
      return
    }
    if (url.absoluteString == "about:blank" || (url.scheme == "about" && url.path == "blank" && url.fragment != nil)) {
      decisionHandler(.allow)
      return
    }
    // WebKit never navigates to a custom scheme or external page itself.
    // A real, user-activated main-frame link can invoke only named routes.
    guard action.navigationType == .linkActivated, action.sourceFrame.isMainFrame else {
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.cancel)
    if NoteLinkIdentity.id(from: url) != nil {
      openInternalNoteLink(url)
    } else if NoteCalendarText.destination(url) != nil {
      openCalendarNoteURL(url)
    } else if ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
      NSWorkspace.shared.open(url)
    } else if url.scheme?.lowercased() == "simplenotes", url.host?.lowercased() == "note-id" {
      showError("Некорректная ссылка на заметку.")
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard webView === preview else { return }
    previewReady = true
    renderMarkdown()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === preview else { return }
    webView.removeFromSuperview()
    preview = nil
    previewReady = false
    lastPreviewPayload = nil
    previewRenderGeneration += 1
    if mode.selectedSegment == 1 {
      if previewRecoveryAttempts < 2 {
        previewRecoveryAttempts += 1
        renderMarkdown()
      } else { finishPreviewLoading(error: true) }
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard webView === preview else { return }
    previewReady = false
    lastPreviewPayload = nil
    previewRenderGeneration += 1
    finishPreviewLoading(error: true)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    guard webView === preview else { return }
    previewReady = false
    lastPreviewPayload = nil
    previewRenderGeneration += 1
    finishPreviewLoading(error: true)
  }
}
