import Foundation

/// What a page is doing that closing it would lose. Both apps ask the page with the same script before a page is
/// archived or unloaded on Flare's own initiative.
enum PageActivityScript {
    /// Evaluates to true when the page holds edited form fields or non-empty editable content.
    static let editedFields = """
    (function(){
      var els=document.querySelectorAll('input,textarea,select,[contenteditable=""],[contenteditable="true"]');
      for(var i=0;i<els.length;i++){var e=els[i];
        if(e.tagName==='TEXTAREA'&&e.value!==e.defaultValue)return true;
        if(e.tagName==='INPUT'){var t=(e.type||'').toLowerCase();
          if(t==='checkbox'||t==='radio'){if(e.checked!==e.defaultChecked)return true;}
          else if(t!=='hidden'&&t!=='submit'&&t!=='button'&&t!=='reset'&&t!=='image'&&t!=='file'&&e.value!==e.defaultValue)return true;}
        if(e.tagName==='SELECT'){for(var j=0;j<e.options.length;j++)if(e.options[j].selected!==e.options[j].defaultSelected)return true;}
        if(e.isContentEditable&&e.textContent.length>0)return true;
      }
      return false;})()
    """
}
