----------------------------- MODULE WindowRoute -----------------------------
EXTENDS Naturals, Sequences, TLC
VARIABLES route, document, pending, result, step
State == <<route, document, pending, result>>
vars == <<State, step>>
Init == /\ route = 1 /\ document = 1 /\ pending = 0 /\ result = "none"
Begin == /\ pending = 0 /\ pending' = route /\ result' = "none"
         /\ UNCHANGED <<route, document>>
Replace == /\ route < 3 /\ route' = route + 1 /\ document' = route'
           /\ UNCHANGED <<pending, result>>
Reload == /\ document' = route /\ UNCHANGED <<route, pending, result>>
Reply == /\ pending # 0 /\ pending' = 0
         /\ result' = IF pending = route THEN "accepted" ELSE "cancelled"
         /\ UNCHANGED <<route, document>>
Next == /\ (Begin \/ Replace \/ Reload \/ Reply) /\ UNCHANGED step
Spec == (Init /\ step = 0) /\ [][Next]_vars
CurrentDocument == document = route
RejectRetiredReply ==
  [][(pending # 0 /\ pending # route /\ pending' = 0) => result' = "cancelled"]_vars

Plan == <<"begin", "replace", "replace", "reload", "reply", "begin", "reply">>
ReplayNext ==
  /\ step < Len(Plan)
  /\ CASE Plan[step + 1] = "begin" -> Begin
       [] Plan[step + 1] = "replace" -> Replace
       [] Plan[step + 1] = "reload" -> Reload
       [] Plan[step + 1] = "reply" -> Reply
  /\ step' = step + 1
Replay == (Init /\ step = 0) /\ [][ReplayNext]_vars /\ WF_vars(ReplayNext)
Finishes == <>(step = Len(Plan))
Export == PrintT(ToString(<<"ROUTE_REPLAY", step,
  IF step = 0 THEN "init" ELSE Plan[step], route, document, result>>))
=============================================================================
