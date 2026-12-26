#Requires AutoHotkey v2.0
#Warn All, Off
; Offline test of the Jev integration (no network, no API key needed):
;   AutoHotkey64.exe tests\test_jev.ahk
#Include ..\lib\Util.ahk
#Include ..\lib\Platform.ahk
#Include ..\lib\Settings.ahk
#Include ..\lib\Layout.ahk
#Include ..\lib\Models.ahk
#Include ..\lib\Decoder.ahk
#Include ..\lib\Output.ahk
#Include ..\lib\Stats.ahk
#Include ..\lib\Llm.ahk
#Include ..\lib\Jev.ahk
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
    pw := false
    TargetId() => 1
    Type(t) => this.Replace(0, t)
    Back(n) => this.Replace(n, "")
    Replace(n, text) {
        this.buf := SubStr(this.buf, 1, StrLen(this.buf) - n) text
    }
    Key(spec) {
    }
    IsPasswordField() => this.pw
}

; Pretends to be Jev: strongly prefers the SECOND word it is offered.
class FakeJev {
    asked := 0
    ctx := ""
    words := []
    Usable() => true
    Request(ctx, words, cb) {
        this.asked += 1
        this.ctx := ctx
        this.words := words
        adds := []
        for i, w in words
            adds.Push(i = 2 ? -0.05 : -6.0)
        cb.Call(words, adds)
        return true
    }
}

; ---- response parsing ---------------------------------------------------------
sample := '{"model":"jev-1.13.0","answers":{"next_word":{"type":"choice","choice":"it' "'" 's","confidence":0.5,'
    . '"probabilities":{"it' "'" 's":0.7,"say \"hi\"":0.2,"caf\u00e9":0.0015,"the":0.0}}},"usage":{"input_tokens":120,"output_tokens":9}}'
words := ["it's", 'say "hi"', "caf" Chr(0xE9), "the", "missing"]
a := JevClient.ParseChoice(sample, words)
check("ParseChoice returns one value per word", IsObject(a) && a.Length = 5)
if IsObject(a) {
    check("apostrophe key", Abs(a[1] - Ln(0.7)) < 1e-9, a[1])
    check("escaped quote key", Abs(a[2] - Ln(0.2)) < 1e-9, a[2])
    check("unicode-escaped key (cafe)", Abs(a[3] - Ln(0.002)) < 1e-9 || Abs(a[3] - Ln(0.0015)) < 1e-9, a[3])
    check("zero probability is floored, not -inf", Abs(a[4] - Ln(JevClient.Floor)) < 1e-9, a[4])
    check("word missing from the answer is floored", Abs(a[5] - Ln(JevClient.Floor)) < 1e-9, a[5])
}
check("ParseChoice rejects garbage", !JevClient.ParseChoice('{"error":"nope"}', ["the"]))
check("Unescape", JevClient.Unescape('a\u00e9\"b') = "a" Chr(0xE9) '"b')

; ---- composer: gating and re-ranking ------------------------------------------
cfg := Settings(root)
cfg.data["learning"] := "1"
cfg.data["live_preview"] := "0"
cfg.data["autocap"] := "0"
cfg.data["jev_weight"] := "1.0"
cfg.data["jev_mode"] := "unsure"
cfg.data["jev_debounce_ms"] := "2000"      ; keep the timer from firing during the test
lex := Lexicon(root "\data\lexicon.txt", root "\data\lexicon_rare.txt")
lm := LetterModel(root "\data\letter_model.txt")
wm := WordModel()
wm.Load(root "\data\word_bigrams.txt")
lay := KeyboardLayout()
lay.Load(root "\layouts\3-key-freq.ini")
try FileDelete(A_Temp "\ak_test_jev_user.dat")
user := UserModel(A_Temp "\ak_test_jev_user.dat")
dec := Decoder(lex, wm, lm, user, lay, cfg.Tuning())

comp := Composer(dec, FakeOut(), cfg, user, Stats(), 0)
comp.ignoreNative := true
fj := FakeJev()
comp.jev := fj
comp.history := "i would like to go to "
for ch in StrSplit("the")
    comp.Key(lay.letterKey[ch])
check("3-key layout gives several exact words for 'the'", comp.nExact >= 2, "nExact=" comp.nExact)
first := comp.cands[1].text
second := comp.cands[2].text

; gate: decoder 'confident' -> Jev must not be asked
cfg.data["jev_margin"] := "0"
comp.RunJev()
check("not asked when the margin gate is closed", fj.asked = 0)

; gate: password field -> never asked
cfg.data["jev_margin"] := "99"
fo := comp.out
fo.pw := true
comp.RunJev()
check("not asked in password fields", fj.asked = 0)
fo.pw := false

; gate: learning off (sensitive text mode) -> never asked
cfg.data["learning"] := "0"
comp.RunJev()
check("not asked while 'learn words' is off", fj.asked = 0)
cfg.data["learning"] := "1"

; every-tap mode ignores the margin
cfg.data["jev_margin"] := "0"
cfg.data["jev_mode"] := "always"
comp.RunJev()
check("every-tap mode asks even when the decoder is confident", fj.asked = 1)
fj.asked := 0
cfg.data["jev_mode"] := "unsure"
cfg.data["jev_margin"] := "99"

; open gate: asked once, sends only the tail of the text, re-ranks
; (read the order right now: the every-tap call above already re-ranked the list)
first := comp.cands[1].text
second := comp.cands[2].text
comp.RunJev()
check("asked when the decoder is unsure", fj.asked = 1)
check("context is what was typed", InStr(fj.ctx, "like to go to"), fj.ctx)
check("at most 6 words are sent", fj.words.Length <= 6, fj.words.Length)
check("Jev's favourite (2nd word) is now first", comp.cands[1].text = second, first " -> " comp.cands[1].text)
check("exact matches still precede completions", comp.cands[1].kind = "exact")

; stale answer (user kept typing) must be ignored
comp.Key(lay.letterKey["h"])
v := comp.version
top := comp.cands[1].text
comp.ApplyJev(v - 1, [comp.cands[2]], ["x"], [0.0])
check("stale Jev answer ignored", comp.cands[1].text = top)

out(fails ? "`n" fails " FAILED" : "`nall passed")
ExitApp(fails ? 1 : 0)
