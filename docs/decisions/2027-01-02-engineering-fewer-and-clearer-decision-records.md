# Record less, and mark what a later record changes

**Context.** One repo reached 197 decision records in three weeks. Its index grew to about 17k tokens, which agents are told to read. Its index marked records as superseded, but the records did not, and many references in the code pointed at them.

**Choice.** The rules ask for a record only when someone could undo the choice by mistake and the code, its comments and its tests would not stop them, or when another rule asks for one. A record that a later one changes says so at its top and on its index line. That note is the only edit an old record gets.

**Reason.** Each record costs reading time and can go stale. A note in the record reaches a reader who followed a reference and never saw the index.

**Alternative.** Archiving old records saves little, since agents read only the ones a task touches, and breaks references to them.

**Date.** 2027-01-02. Kyle asked for the change after an assessment of one repo's records.

**Reopen if.** Choices that were left unrecorded get undone by mistake.
