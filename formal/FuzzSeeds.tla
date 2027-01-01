---- MODULE FuzzSeeds ----
\* Models seed, replay, checkFile and checkDir in zig/fuzz_corpus.zig and the corpus check in build.zig.
EXTENDS Naturals, Sequences

CONSTANTS LoseBytes, LeaveUnread, IgnoreName, IgnoreContent, UngatedStep, TypeBroken

Seeds == {"text", "binary"}
Files == {"text", "binaryname", "binarycontent"}
\* An empty sequence stands for an absent or empty directory.
Corpora == {<<>>} \cup {<<a>> : a \in Files} \cup {<<a, b>> : a \in Files, b \in Files}
Steps == {1, 2}

Accepts(f) ==
    CASE f = "binaryname" -> IgnoreName
      [] f = "binarycontent" -> IgnoreContent
      [] OTHER -> TRUE

VARIABLES phase, seed, stored, files, at, refused, started, unread

vars == <<phase, seed, stored, files, at, refused, started, unread>>

Init ==
    /\ phase = IF TypeBroken THEN "lost" ELSE "move"
    /\ seed \in Seeds
    /\ stored = "none"
    /\ files \in Corpora
    /\ at = 1
    /\ refused = FALSE
    /\ started = {}
    /\ unread = 0

Move ==
    /\ phase = "move"
    /\ phase' = "scan"
    /\ stored' = IF LoseBytes THEN "none" ELSE seed
    /\ UNCHANGED <<seed, files, at, refused, started, unread>>

Scan ==
    /\ phase = "scan"
    /\ at <= Len(files)
    /\ IF Accepts(files[at])
         THEN /\ at' = at + 1
              /\ UNCHANGED <<phase, refused>>
         ELSE /\ phase' = "checked"
              /\ refused' = TRUE
              /\ UNCHANGED at
    /\ UNCHANGED <<seed, stored, files, started, unread>>

Scanned ==
    /\ phase = "scan"
    /\ at > Len(files)
    /\ phase' = "checked"
    /\ UNCHANGED <<seed, stored, files, at, refused, started, unread>>

Start(s) ==
    /\ phase = "checked"
    /\ s \notin started
    /\ (~refused \/ (UngatedStep /\ s = 2))
    /\ started' = started \cup {s}
    /\ unread' = IF LeaveUnread THEN 1 ELSE 0
    /\ UNCHANGED <<phase, seed, stored, files, at, refused>>

Done ==
    /\ phase \in {"checked", "lost"}
    /\ UNCHANGED vars

Next == Move \/ Scan \/ Scanned \/ (\E s \in Steps : Start(s)) \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"move", "scan", "checked"}
    /\ seed \in Seeds
    /\ stored \in Seeds \cup {"none"}
    /\ files \in Corpora
    /\ at \in 1..3
    /\ refused \in BOOLEAN
    /\ started \subseteq Steps
    /\ unread \in {0, 1}

SeedKept == phase # "move" => stored = seed

SeedReadWhole == started # {} => unread = 0

BinaryNameRefused ==
    phase = "checked" /\ (\E i \in 1..Len(files) : files[i] = "binaryname") => refused

BinaryContentRefused ==
    phase = "checked" /\ (\E i \in 1..Len(files) : files[i] = "binarycontent") => refused

EveryStepGated ==
    started # {} => phase = "checked" /\ \A i \in 1..Len(files) : files[i] = "text"
====
