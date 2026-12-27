// Safari runs this in the page that's being shared, and gives View JSON what it returns. The page is
// already loaded, so nothing is downloaded, and Bracket doesn't go online.
var Page = function() {};

Page.prototype.run = function(arguments) {
    var selected = window.getSelection().toString();
    var body = document.body;
    // Safari shows JSON as text. A web page's text leaves out its scripts and styles.
    var isWebPage = /html|xml/.test(document.contentType);
    var text = selected.trim() ? selected : !body ? "" : isWebPage ? body.innerText : body.textContent;
    // An extension doesn't have the memory for much more.
    var isTooBig = text.length > 20000000;
    arguments.completionFunction({ address: document.URL, text: isTooBig ? "" : text, isTooBig: isTooBig });
};

var ExtensionPreprocessingJS = new Page();
