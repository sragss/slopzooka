--------------------------- MODULE TerminalCommand ---------------------------
EXTENDS Naturals, Sequences, TLC
VARIABLES phase, attempts, writes, step
Delivery == <<phase, attempts, writes>>
vars == <<Delivery, step>>
Init == /\ phase = "idle" /\ attempts = 0 /\ writes = 0
Send == /\ phase \in {"idle", "retry"} /\ attempts < 2
        /\ phase' = "sending" /\ attempts' = attempts + 1 /\ UNCHANGED writes
\* The service retains the one command ID for this session.
Apply == /\ phase = "sending" /\ phase' = "reply"
         /\ writes' = IF writes = 0 THEN 1 ELSE writes
         /\ UNCHANGED attempts
Lose == /\ phase = "reply" /\ phase' = "retry" /\ UNCHANGED <<attempts, writes>>
Acknowledge == /\ phase = "reply" /\ phase' = "done" /\ UNCHANGED <<attempts, writes>>
Next == /\ (Send \/ Apply \/ Lose \/ Acknowledge) /\ UNCHANGED step
Spec == (Init /\ step = 0) /\ [][Next]_vars
OneWrite == writes <= 1
ConfirmedWrite == phase = "done" => writes = 1

Plan == <<"send", "apply", "lose", "send", "apply", "acknowledge">>
ReplayNext ==
  /\ step < Len(Plan)
  /\ CASE Plan[step + 1] = "send" -> Send
       [] Plan[step + 1] = "apply" -> Apply
       [] Plan[step + 1] = "lose" -> Lose
       [] Plan[step + 1] = "acknowledge" -> Acknowledge
  /\ step' = step + 1
Replay == (Init /\ step = 0) /\ [][ReplayNext]_vars /\ WF_vars(ReplayNext)
Finishes == <>(step = Len(Plan))
Export == PrintT(ToString(<<"COMMAND_REPLAY", step,
    IF step = 0 THEN "init" ELSE Plan[step], phase, attempts, writes>>))
=============================================================================
