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

EventNames == {"open", "close", "remoteOpen", "begin", "commit", "deliver", "lose", "restart"}
WindowEvents == {"open", "close", "remoteOpen"}
Events == UNION {IF name \in WindowEvents THEN {<<name, id>> : id \in Windows}
                 ELSE {<<name, "">>} : name \in EventNames}
Apply(event) ==
  CASE event[1] = "open" -> Intent(event[2], "open")
    [] event[1] = "close" -> Intent(event[2], "close")
    [] event[1] = "remoteOpen" -> RemoteOpen(event[2])
    [] event[1] = "begin" -> Begin
    [] event[1] = "commit" -> Commit
    [] event[1] = "deliver" -> Deliver
    [] event[1] = "lose" -> Lose
    [] event[1] = "restart" -> Restart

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

ReplayEvent(n) ==
  IF n = 0 THEN <<"init", "">>
  ELSE <<Plan[n], CASE Plan[n] = "remoteOpen" -> "b"
                    [] Plan[n] \in WindowEvents -> "a"
                    [] OTHER -> "">>
ReplayInit == Init /\ scenario \in DOMAIN Plans /\ step = 0
ReplayNext ==
  /\ step < Len(Plan)
  /\ Apply(ReplayEvent(step + 1))
  /\ step' = step + 1
  /\ UNCHANGED scenario
ReplaySpec == ReplayInit /\ [][ReplayNext]_vars /\ WF_vars(ReplayNext)
ReplayFinishes == <>(step = Len(Plan))

Ordered(ids) == SelectSeq(<<"a", "b">>, LAMBDA id : id \in ids)
Observed == <<mac.revision, Ordered(mac.windows), <<client.pending["a"], client.pending["b"]>>,
             Ordered(Overlay(client.snapshot, client.pending)),
             save.phase, save.revision, Ordered(save.windows), save.status>>

Export == PrintT(ToString(<<"LAYOUT_REPLAY", scenario, step, ReplayEvent(step), Observed>>))

\* Include unobserved fields so every edge belongs to its full abstract state.
Key == ToString(Sync)

GraphInit ==
  /\ Init /\ scenario = "all" /\ step = 0
  /\ PrintT(ToString(<<"LAYOUT_ROOT", Key, Observed>>))

GraphNext ==
  /\ \E event \in Events :
       /\ Apply(event)
       /\ Sync' # Sync
       /\ PrintT(ToString(<<"LAYOUT_EDGE", Key, Key', event, Observed'>>))
  /\ UNCHANGED <<scenario, step>>

GraphSpec == GraphInit /\ [][GraphNext]_vars
=============================================================================
