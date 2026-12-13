----------------------------- MODULE LaunchRetry -----------------------------
EXTENDS Naturals, FiniteSets, Sequences, TLC

\* One host and tool. LauncherState serializes attempts, so other intents
\* can intervene only after a reply arrives or is lost.
Intents == {"a", "b"}
MaxAttempts == 3
Zero == [i \in Intents |-> 0]
VARIABLES attempts, pending, prepared, requests, worktrees, sessions, opened, history
vars == <<attempts, pending, prepared, requests, worktrees, sessions, opened, history>>
Init == /\ attempts = Zero /\ pending = Zero /\ prepared = {}
        /\ requests = Zero /\ worktrees = {} /\ sessions = {} /\ opened = {} /\ history = <<>>

\* Each Mac ledger records <<intent, request ID, attempt that committed>>.
\* A fresh ID is the pair of intent and first attempt number.
Commit(log, i, id) ==
  IF \E entry \in log : entry[2] = id THEN log
  ELSE log \cup {<<i, id, attempts[i] + 1>>}

Count(log, i) == Cardinality({entry \in log : entry[1] = i})
\* The user retries unfinished launches and the last attempt gets both replies.
Attempt(i, outcome) ==
  /\ i \notin opened /\ attempts[i] < MaxAttempts
  /\ outcome = "ok" \/ (attempts[i] + 1 < MaxAttempts /\ outcome \in {"loseWorkspace", "loseSession"})
  /\ outcome = "loseWorkspace" => i \notin prepared
  /\ attempts' = [attempts EXCEPT ![i] = @ + 1]
  /\ LET key == IF pending[i] = 0 THEN attempts[i] + 1 ELSE pending[i]
         id == <<i, key>>
     IN /\ pending' = [pending EXCEPT ![i] = IF outcome = "ok" THEN 0 ELSE key]
        /\ requests' = IF i \in prepared THEN requests ELSE [requests EXCEPT ![i] = @ + 1]
        /\ worktrees' = IF i \in prepared THEN worktrees ELSE Commit(worktrees, i, id)
        /\ sessions' = IF outcome = "loseWorkspace" THEN sessions ELSE Commit(sessions, i, id)
  /\ prepared' = IF outcome = "loseSession" THEN prepared \cup {i} ELSE prepared \ {i}
  /\ opened' = IF outcome = "ok" THEN opened \cup {i} ELSE opened
  /\ history' = Append(history, <<i, outcome, requests'[i], Count(worktrees', i),
                                  Count(sessions', i), IF i \in opened' THEN 1 ELSE 0>>)

Next == \E i \in Intents, outcome \in {"loseWorkspace", "loseSession", "ok"} : Attempt(i, outcome)
Spec == Init /\ [][Next]_vars /\ WF_vars(Next)
OneWorktree == \A i \in Intents : Count(worktrees, i) <= 1
OneSession == \A i \in Intents : Count(sessions, i) <= 1
SameIdentity == \A s \in sessions : \E w \in worktrees : w[1] = s[1] /\ w[2] = s[2]
Confirmed == \A i \in opened : Count(sessions, i) = 1
Retained == \A s \in sessions : s[1] \in opened \cup prepared
Recovered == <>(opened = Intents)

\* Keep histories distinct even when their final states coincide.
Export == opened # Intents \/ PrintT(ToString(<<"LAUNCH_REPLAY", history>>))
=============================================================================
