----------------------------- MODULE LayoutSync -----------------------------
EXTENDS Naturals, FiniteSets, Sequences, TLC

Windows == {"a", "b"}
Intents == {"none", "open", "close"}
MaxRevision == 3
NoIntent == [id \in Windows |-> "none"]

VARIABLES mac, client, save, scenario, step

Sync == <<mac, client, save>>
vars == <<Sync, scenario, step>>

Idle == [phase |-> "idle", revision |-> 0, windows |-> {}, captured |-> NoIntent,
         status |-> 0, saved |-> [revision |-> 0, windows |-> {}]]

Init ==
  /\ mac = [revision |-> 0, windows |-> {}]
  /\ client = [snapshot |-> {}, pending |-> NoIntent]
  /\ save = Idle

Overlay(windows, intent) ==
  {id \in Windows : intent[id] = "open" \/ (intent[id] = "none" /\ id \in windows)}

Intent(id, value) ==
  /\ client' = [client EXCEPT !.pending[id] = value]
  /\ UNCHANGED <<mac, save>>

Begin ==
  /\ save.phase = "idle"
  /\ client.pending # NoIntent
  /\ client' = [client EXCEPT !.snapshot = mac.windows]
  /\ save' = [Idle EXCEPT !.phase = "request", !.revision = mac.revision,
               !.windows = Overlay(mac.windows, client.pending), !.captured = client.pending]
  /\ UNCHANGED mac

Commit ==
  /\ save.phase = "request"
  /\ LET current == save.revision = mac.revision
         changed == current /\ save.windows # mac.windows
     IN /\ (~changed \/ mac.revision < MaxRevision)
        /\ mac' = IF changed THEN [revision |-> mac.revision + 1, windows |-> save.windows] ELSE mac
        /\ save' = [save EXCEPT !.phase = "reply", !.saved = mac',
                     !.status = IF current THEN 200 ELSE 409]
  /\ UNCHANGED client

Deliver ==
  /\ save.phase = "reply"
  /\ client' = IF save.status = 200
      THEN [snapshot |-> save.saved.windows, pending |->
             [id \in Windows |-> IF client.pending[id] = save.captured[id]
                                  THEN "none" ELSE client.pending[id]]]
      ELSE client
  /\ save' = Idle
  /\ UNCHANGED mac

Lose ==
  /\ save.phase = "reply"
  /\ save' = Idle
  /\ UNCHANGED <<mac, client>>

Restart ==
  /\ save.phase = "idle"
  /\ client' = [client EXCEPT !.snapshot = {}]
  /\ UNCHANGED <<mac, save>>

RemoteOpen(id) ==
  /\ id \notin mac.windows
  /\ mac.revision < MaxRevision
  /\ mac' = [revision |-> mac.revision + 1, windows |-> mac.windows \cup {id}]
  /\ UNCHANGED <<client, save>>

Next ==
  /\ \/ \E id \in Windows : Intent(id, "open") \/ Intent(id, "close") \/ RemoteOpen(id)
     \/ Begin \/ Commit \/ Deliver \/ Lose \/ Restart
  /\ UNCHANGED <<scenario, step>>

Spec == (Init /\ scenario = "all" /\ step = 0) /\ [][Next]_vars

TypeOK ==
  /\ mac.revision \in 0..MaxRevision
  /\ mac.windows \subseteq Windows
  /\ client.snapshot \subseteq Windows
  /\ client.pending \in [Windows -> Intents]
  /\ save.phase \in {"idle", "request", "reply"}

CloseSurvivesLateReply ==
  [][(save.phase = "reply" /\ save.status = 200 /\ save'.phase = "idle") =>
       \A id \in Windows :
         (save.captured[id] = "open" /\ client.pending[id] = "close") =>
           client.pending'[id] = "close"]_vars

ConflictPreservesMac ==
  [][(save.phase = "request" /\ save.revision # mac.revision /\ save'.phase = "reply") =>
       (mac' = mac /\ save'.status = 409)]_vars

Plans == [
  newer_close |-> <<"open", "begin", "commit", "close", "deliver", "restart",
                    "begin", "commit", "deliver">>,
  lost_reply |-> <<"open", "begin", "commit", "lose", "restart", "begin", "commit", "deliver",
                   "close", "begin", "remoteOpen", "commit", "deliver",
                   "begin", "commit", "deliver">>
]
Plan == Plans[scenario]

ReplayInit == Init /\ scenario \in DOMAIN Plans /\ step = 0
ReplayNext ==
  /\ step < Len(Plan)
  /\ CASE Plan[step + 1] = "open" -> Intent("a", "open")
       [] Plan[step + 1] = "close" -> Intent("a", "close")
       [] Plan[step + 1] = "remoteOpen" -> RemoteOpen("b")
       [] Plan[step + 1] = "begin" -> Begin
       [] Plan[step + 1] = "commit" -> Commit
       [] Plan[step + 1] = "deliver" -> Deliver
       [] Plan[step + 1] = "lose" -> Lose
       [] Plan[step + 1] = "restart" -> Restart
  /\ step' = step + 1
  /\ UNCHANGED scenario
ReplaySpec == ReplayInit /\ [][ReplayNext]_vars /\ WF_vars(ReplayNext)
ReplayFinishes == <>(step = Len(Plan))

Ordered(ids) == SelectSeq(<<"a", "b">>, LAMBDA id : id \in ids)
Export ==
  PrintT(ToString(<<"LAYOUT_REPLAY", scenario, step,
    IF step = 0 THEN "init" ELSE Plan[step],
    mac.revision, Ordered(mac.windows), client.pending["a"],
    Ordered(Overlay(client.snapshot, client.pending)),
    save.phase, save.revision, Ordered(save.windows), save.status>>))
=============================================================================
