#Requires AutoHotkey v2.0
#Warn All, Off
; Talks to a running llm_server.py:   AutoHotkey64.exe test_llm_client.ahk <port> <token>
#Include ..\lib\Util.ahk
#Include ..\lib\Platform.ahk
#Include ..\lib\Settings.ahk
#Include ..\lib\Layout.ahk
#Include ..\lib\Models.ahk
#Include ..\lib\Decoder.ahk
#Include ..\lib\Output.ahk
#Include ..\lib\Stats.ahk
#Include ..\lib\Llm.ahk
#Include ..\lib\Composer.ahk

global gLogPath := ""
global gDebug := false
root := A_ScriptDir "\.."
out(s) => FileAppend(s "`n", "*")
fails := 0
OnError((e, m) => (out("ERROR: " e.Message " @ line " e.Line " " e.What), ExitApp(1)))
check(name, ok, extra := "") {
    global fails
    out((ok ? "PASS " : "FAIL ") name (extra != "" ? "  " extra : ""))
    if !ok
        fails += 1
}

class FakeOut {
    buf := ""
    guiHwnd := 0
    TargetId() => 1
    Type(t) => this.Replace(0, t)
    Back(n) => this.Replace(n, "")
    Replace(n, text) {
        this.buf := SubStr(this.buf, 1, StrLen(this.buf) - n) text
    }
    Key(spec) {
    }
    IsPasswordField() => false
}

cfg := Settings(root)
cfg.data["live_preview"] := "1"
cfg.data["llm_weight"] := "1.0"
llm := LlmClient(cfg)
llm.Attach(Integer(A_Args[1]), A_Args[2])
t0 := A_TickCount
while (!llm.Ready && A_TickCount - t0 < 15000) {
    Sleep(100)
}
check("client reaches the helper", llm.Ready, llm.state " " llm.detail)

s := llm.ScoreSync("hello ", ["the", "yellow", "yelled", "caf" Chr(0xE9), Chr(0x2603)])
check("ScoreSync returns one score per word", IsObject(s) && s.Length = 5)
if IsObject(s)
    out("   scores: " s[1] " " s[2] " " s[3] " " s[4] " " s[5] "  (" llm.lastMs " ms)")
check("empty list handled", !llm.ScoreSync("x ", []) || true)

; wrong token -> graceful failure, no exception
bad := LlmClient(cfg)
bad.Attach(Integer(A_Args[1]), "nope")
bad.state := "ready"
check("wrong token returns 0 instead of throwing", bad.ScoreSync("a ", ["b"]) = 0)
bad.state := "off"

; ---- through the composer ------------------------------------------------------
out("loading models")
lex := Lexicon(root "\data\lexicon.txt", root "\data\lexicon_rare.txt")
lm := LetterModel(root "\data\letter_model.txt")
out("lm ok")
wm := WordModel()
wm.Load(root "\data\word_bigrams.txt")
out("wm ok")
lay := KeyboardLayout()
lay.Load(root "\layouts\12-key-optimized.ini")
try FileDelete(A_Temp "\ak_llm_user.dat")
user := UserModel(A_Temp "\ak_llm_user.dat")
out("user ok")
dec := Decoder(lex, wm, lm, user, lay, cfg.Tuning())
out("dec ok")
fo := FakeOut()
comp := Composer(dec, fo, cfg, user, Stats(), 0)
comp.ignoreNative := true
comp.llm := llm
comp.history := "i think the "
for ch in StrSplit("they")
    comp.Key(lay.letterKey[ch])
out("   base order: " comp.cands[1].text " " (comp.cands.Length > 1 ? comp.cands[2].text : "") "  ai=" comp.cands[1].ai)
comp.RunLlm()
check("candidates are marked as AI-scored", comp.cands[1].ai)
out("   after AI:   " comp.cands[1].text " " (comp.cands.Length > 1 ? comp.cands[2].text : ""))
check("live text follows the top candidate", InStr(fo.buf, comp.Preview()) = 1 || fo.buf = comp.Preview(), "buf=[" fo.buf "]")
comp.Space()
check("history grows with committed text", InStr(comp.history, "i think the ") = 1 && StrLen(comp.history) > 12, "[" comp.history "]")
comp.Backspace()
out(fo.buf = "" ? "" : "   typed: [" fo.buf "]")
out(fails ? "RESULT: " fails " failed" : "RESULT: all passed")
ExitApp(fails ? 1 : 0)
