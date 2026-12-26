; ---------------------------------------------------------------------------
; Stats - session counters (kept in memory only)
; ---------------------------------------------------------------------------
class Stats {
    presses := 0
    chars := 0
    words := 0
    corrections := 0
    clean := 0
    t0 := 0

    __New() {
        this.t0 := A_TickCount
    }

    Press() {
        this.presses += 1
    }

    Correction() {
        this.corrections += 1
    }

    Word(text, corrected) {
        this.words += 1
        this.chars += StrLen(text)
        if !corrected
            this.clean += 1
    }

    Accuracy() => this.words ? 100.0 * this.clean / this.words : 100.0
    PressesPerChar() => this.chars ? this.presses / this.chars : 0.0
    Minutes() => (A_TickCount - this.t0) / 60000

    Summary(keyCount) {
        return "Physical keys:  " keyCount "`n"
            . "Key presses:  " this.presses "`n"
            . "Words typed:  " this.words "`n"
            . "Characters:  " this.chars "`n"
            . "Presses per character:  " Round(this.PressesPerChar(), 2) "`n"
            . "Words right first time:  " Round(this.Accuracy(), 1) "%`n"
            . "Corrections:  " this.corrections "`n"
            . "Session:  " Round(this.Minutes(), 1) " min"
    }
}
