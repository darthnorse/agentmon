/// What the host sent while the stand-in for Claude played its recordings.
enum Sample {
    static let firstState = #"""
        {"t":"state","version":1,"agent":"claude","id":"ffe0c115-977a-4e9f-b983-b2481f42e9ff","folder":"/work","model":"claude-standin","mode":"default","status":"waiting","since":1798094962,"turns":0,"changes":2,"endedBecause":"","models":[{"id":"default","name":"Default","detail":"The recommended model"},{"id":"opus","name":"Opus","detail":"For hard work"},{"id":"haiku","name":"Haiku","detail":"For quick answers"}],"modes":[{"id":"default","name":"Asks first","unsafe":false},{"id":"acceptEdits","name":"Edits freely","unsafe":false},{"id":"plan","name":"Plans only","unsafe":false},{"id":"auto","name":"Automatic","unsafe":false},{"id":"bypassPermissions","name":"Skips all checks","unsafe":true}],"commands":[{"name":"compact","detail":"Shorten the conversation","hint":"[instructions]"},{"name":"review","detail":"Review the changes","hint":""}],"tasks":[],"items":[{"id":"54fe5c69-fcfa-4e51-9a59-4e29afb631da","kind":"user","text":"command"},{"id":"msg_08fb807c_1","kind":"text","text":"I'll look up the newest version."},{"id":"toolu_08fb807c_1","kind":"step","step":{"verb":"run","title":"npm view left-pad version","state":"running"}},{"id":"request/ask_08fb807c_1","kind":"request","request":{"ask":"command","title":"Claude wants to run a command","command":"npm view left-pad version","text":"Show the newest version\n\nThis command requires approval","choices":[{"id":"allow","label":"Allow","detail":""},{"id":"always","label":"Always allow in this project","detail":"npm view *"},{"id":"deny","label":"Don't allow","detail":""}]}}],"earlier":false}
        """#
    static let laterState = #"""
        {"t":"state","version":1,"agent":"claude","id":"44d4ac34-c1fd-4fda-9a9d-3fdb1501e3e4","folder":"/work","model":"claude-standin","mode":"default","status":"working","since":1798094870,"turns":4,"changes":15,"endedBecause":"","models":[{"id":"default","name":"Default","detail":"The recommended model"},{"id":"opus","name":"Opus","detail":"For hard work"},{"id":"haiku","name":"Haiku","detail":"For quick answers"}],"modes":[{"id":"default","name":"Asks first","unsafe":false},{"id":"acceptEdits","name":"Edits freely","unsafe":false},{"id":"plan","name":"Plans only","unsafe":false},{"id":"auto","name":"Automatic","unsafe":false},{"id":"bypassPermissions","name":"Skips all checks","unsafe":true}],"commands":[{"name":"compact","detail":"Shorten the conversation","hint":"[instructions]"},{"name":"review","detail":"Review the changes","hint":""}],"tasks":[{"id":"b0f0d47f0_2","kind":"shell","title":"Check the links","started":1798094870845,"state":"running"}]}
        """#
    static let unreadMessage = #"""
        {"t":"item","item":{"id":"79a1c2b5-1192-4bb3-9ec5-6daaaa406163","kind":"user","text":"steps please","unread":true}}
        """#
    static let replyBegins = #"""
        {"t":"item","item":{"id":"msg_89868001_1","kind":"text","text":"I'll read the brief, "}}
        """#
    static let replyGoesOn = #"""
        {"t":"text","id":"msg_89868001_1","text":"then make the change."}
        """#
    static let failedStep = #"""
        {"t":"item","item":{"id":"toolu_89868001_4","kind":"step","step":{"verb":"run","title":"ls missing.txt","state":"failed","output":"Exit code 1\nls: missing.txt: No such file or directory"}}}
        """#
    static let editStep = #"""
        {"t":"item","item":{"id":"toolu_89868001_2","kind":"step","step":{"verb":"edit","title":"brief.md","state":"done","changes":[{"path":"/work/docs/brief.md","diff":"@@ -1,3 +1,4 @@\n # Brief\n \n-The grid has two columns.\n+The grid has three columns.\n+Each is at least 320 points wide.\n"}]}}}
        """#
    static let question = #"""
        {"t":"item","item":{"id":"request/toolu_553c618b_1","kind":"request","request":{"ask":"question","title":"Claude has questions","questions":[{"title":"Colour","text":"Which colour should the button have?","options":[{"label":"Red","detail":"Stands out the most."},{"label":"Blue","detail":"Matches the links."}],"several":false},{"title":"Places","text":"Where should it appear?","options":[{"label":"Home","detail":"On the first page."},{"label":"Settings","detail":"At the bottom of the settings."},{"label":"Menu","detail":"As the last entry of the menu."}],"several":true}],"outcome":"answered","answers":[["Red"],["Home"]]}}}
        """#
    static let edit = #"""
        {"t":"item","item":{"id":"request/ask_51042926_1","kind":"request","request":{"ask":"edit","title":"Claude wants to change a file","changes":[{"path":"/work/notes.md","diff":"@@ -1,1 +1,1 @@\n-# Nots\n+# Notes\n"}],"choices":[{"id":"allow","label":"Allow","detail":""},{"id":"always","label":"Allow all edits in this conversation","detail":""},{"id":"deny","label":"Don't allow","detail":""}]}}}
        """#
    static let notice = #"""
        {"t":"item","item":{"id":"9d262fae-215c-434e-8ed5-360d1ebba7b7","kind":"notice","text":"Stopped"}}
        """#
    static let older = #"""
        {"t":"older","items":[{"id":"79a1c2b5-1192-4bb3-9ec5-6daaaa406163","kind":"user","text":"steps please"},{"id":"msg_89868001_1","kind":"text","text":"I'll read the brief, then make the change."}],"earlier":false}
        """#
    static let full = #"""
        {"t":"full","item":{"id":"toolu_89868001_1","kind":"step","step":{"verb":"read","title":"brief.md","state":"done","output":"1\t# Brief\n2\t\n3\tThe grid has two columns.\n"}}}
        """#
    static let output = #"""
        {"t":"output","id":"b0f0d47f0_2","text":""}
        """#
    static let refused = #"""
        {"t":"refused","id":"gone","reason":"This no longer waits for an answer."}
        """#
}
