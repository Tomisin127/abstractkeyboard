#Requires AutoHotkey v2.0
#Warn All, StdOut
#Warn LocalSameAsGlobal, Off
#Include ..\lib\Util.ahk
#Include ..\lib\Platform.ahk
#Include ..\lib\Settings.ahk
#Include ..\lib\Layout.ahk
#Include ..\lib\Models.ahk
#Include ..\lib\Decoder.ahk
#Include ..\lib\Output.ahk
#Include ..\lib\Stats.ahk
#Include ..\lib\Composer.ahk

global gLogPath := ""
global gDebug := false
root := A_ScriptDir "\.."
out(s) => FileAppend(s "`n", "*")

class FakeOut {
    buf := ""
    guiHwnd := 0
    TargetId() => 1
    Type(t) {
        this.buf .= t
    }
    Back(n) {
        this.buf := SubStr(this.buf, 1, StrLen(this.buf) - n)
    }
    Replace(n, text) {
        this.Back(n)
        this.buf .= text
    }
    Key(spec) {
        if (spec = "{Enter}")
            this.buf .= "`n"
        else if (spec = "{Backspace}")
            this.Back(1)
    }
    IsPasswordField() => false
}

t0 := A_TickCount
cfg := Settings(root)
lex := Lexicon(root "\data\lexicon.txt", root "\data\lexicon_rare.txt")
lm := LetterModel(root "\data\letter_model.txt")
wm := WordModel()
wm.Load(root "\data\word_bigrams.txt")
out("load ms: " (A_TickCount - t0))

passage := "i think that we should go to the market and buy some fresh bread before the rain starts. "
    . "she said it was the best day of her life and i do not know what to say. "
    . "please send me the report by tomorrow morning and let me know if you have any questions."

for lname in ["12-key.ini", "12-key-optimized.ini", "8-key.ini", "8-key-optimized.ini", "6-key-optimized.ini", "3-key-freq.ini"] {
    lay := KeyboardLayout()
    lay.Load(root "\layouts\" lname)
    user := UserModel(A_Temp "\ak_test_user_" lname ".dat")
    dec := Decoder(lex, wm, lm, user, lay, cfg.Tuning())
    t1 := A_TickCount
    ok := 0, total := 0, maxMs := 0
    prev := ""
    for w in StrSplit(RegExReplace(passage, "[^a-z ]", ""), " ") {
        if (w = "")
            continue
        presses := []
        loop parse w
            presses.Push({id: lay.letterKey[A_LoopField], pin: ""})
        a := A_TickCount
        r := dec.Decode(presses, prev)
        maxMs := Max(maxMs, A_TickCount - a)
        total += 1
        if (r.list.Length && StrLower(r.list[1].text) = w)
            ok += 1
        else if (lname = "12-key.ini")
            out("   miss: " w " -> " (r.list.Length ? r.list[1].text : "?"))
        prev := w
    }
    out(lname ": top-1 " ok "/" total "  (" Round(100 * ok / total) "%)  total " (A_TickCount - t1) " ms, slowest word " maxMs " ms")
}

; ---- composer behaviour -------------------------------------------------
lay := KeyboardLayout()
lay.Load(root "\layouts\12-key.ini")
user := UserModel(A_Temp "\ak_test_user2.dat")
try FileDelete(A_Temp "\ak_test_user2.dat")
user := UserModel(A_Temp "\ak_test_user2.dat")
dec := Decoder(lex, wm, lm, user, lay, cfg.Tuning())
fo := FakeOut()
cfg.data["autocap"] := "1"
cfg.data["autospace"] := "1"
cfg.data["learning"] := "0"
comp := Composer(dec, fo, cfg, user, Stats(), 0)
comp.ignoreNative := true
word(w) {
    loop parse w
        comp.Key(lay.letterKey[A_LoopField])
}
word("hello"), comp.Space()
word("world"), comp.Punct(".")
word("dont")
; apostrophe contractions: type d-o-n-'-t
comp.presses := []
for ch in StrSplit("don") {
    comp.Key(lay.letterKey[ch])
}
comp.Apostrophe()
comp.Key(lay.letterKey["t"])
out("contraction top: " comp.cands[1].text)
comp.Space()
word("this"), comp.Space()
comp.Undo()
out("after undo preview: " comp.Preview() "  buf=[" fo.buf "]")
comp.Cancel()
; pin
comp.Key(lay.letterKey["p"]), comp.Pin(lay.letterKey["a"]), comp.Key(lay.letterKey["u"]), comp.Key(lay.letterKey["l"])
out("pin/oov top: " comp.cands[1].text " kind=" comp.cands[1].kind)
comp.Space()
out("typed buffer: [" fo.buf "]")

; ---- live preview mode -------------------------------------------------------
fo2 := FakeOut()
cfg.data["live_preview"] := "1"
cfg.data["autocap"] := "0"
comp2 := Composer(dec, fo2, cfg, user, Stats(), 0)
comp2.ignoreNative := true
for ch in StrSplit("hello")
    comp2.Key(lay.letterKey[ch])
out("live buf after 'hello' keys: [" fo2.buf "]")
comp2.Backspace()
out("live buf after backspace:    [" fo2.buf "]  preview=" comp2.Preview())
comp2.Key(lay.letterKey["o"])
comp2.Space()
out("live buf after space:        [" fo2.buf "]")
comp2.Key(lay.letterKey["a"]), comp2.Key(lay.letterKey["t"])
comp2.Cycle(1)
out("cycled: [" fo2.buf "]  top=" comp2.cands[1].text)
comp2.Cancel()
out("cancel:  [" fo2.buf "]")
comp2.Backspace()
out("plain backspace on empty: [" fo2.buf "]")

; ---- 3-key layout: the incremental spelling guess equals a from-scratch one ------------------
lay3 := KeyboardLayout()
lay3.Load(root "\layouts\3-key-freq.ini")
dec3 := Decoder(lex, wm, lm, UserModel(A_Temp "\ak_test_user3.dat"), lay3, cfg.Tuning())
presses3 := []
same := true
for ch in StrSplit("zxqjvkhelloqz") {
    presses3.Push({id: lay3.letterKey[ch], pin: ""})
    inc := dec3.Guess(presses3, 4)              ; builds on the cached beam
    dec3.gToks := []
    dec3.gBeams := []
    full := dec3.Guess(presses3, 4)             ; from scratch
    for i, c in inc {
        if (c.text != full[i].text)
            same := false
    }
}
out("3-key incremental guess == fresh guess: " (same ? "yes" : "NO"))
