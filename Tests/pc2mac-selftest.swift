import Foundation

var failed = 0
func check(_ name: String, _ got: String, _ want: String) {
    if got == want { print("PASS: \(name)") } else { failed += 1; print("FAIL: \(name): got \(got) want \(want)") }
}
check("drive path", MacDragReceive.scpRemotePath(#"C:\Users\x\a b.txt"#), "/C:/Users/x/a b.txt")
check("brackets escaped", MacDragReceive.scpRemotePath(#"C:\Users\x\a[1].txt"#), #"/C:/Users/x/a\[1\].txt"#)
check("star and question", MacDragReceive.scpRemotePath(#"C:\d\x*y?.txt"#), #"/C:/d/x\*y\?.txt"#)
check("unicode untouched", MacDragReceive.scpRemotePath(#"C:\Users\x\café 日本.txt"#), "/C:/Users/x/café 日本.txt")
check("parse ok", MacDragReceive.parseFiles(Data(#"{"ok":true,"source":"selection","files":["C:\\a.txt"]}"#.utf8)).joined(), #"C:\a.txt"#)
check("parse empty", "\(MacDragReceive.parseFiles(Data(#"{"ok":true,"source":"none","files":[]}"#.utf8)).count)", "0")
check("parse not ok", "\(MacDragReceive.parseFiles(Data(#"{"ok":false}"#.utf8)).count)", "0")
print("pc2mac-selftest: \(failed) failed")
exit(failed == 0 ? 0 : 1)
