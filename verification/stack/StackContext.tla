------------------------ MODULE StackContext ------------------------
VARIABLES explicit, environment, saved, confirmation, write, body, phase, chosen
inputs == <<explicit, environment, saved, confirmation, write, body>>
vars == <<inputs, phase, chosen>>
Contexts == {"", "dev", "prod"}
Init == /\ explicit \in Contexts /\ environment \in Contexts
        /\ saved \in Contexts /\ confirmation \in Contexts
        /\ write \in BOOLEAN /\ body \in BOOLEAN
        /\ phase = "start" /\ chosen = ""
Select == IF explicit # "" THEN explicit
          ELSE IF environment # "" THEN environment ELSE saved
Valid == IF write THEN explicit # "" /\ confirmation = explicit
         ELSE confirmation = "" /\ ~body
Resolve == /\ phase = "start"
           /\ UNCHANGED inputs
           /\ chosen' = Select
           /\ phase' = IF Valid /\ Select # "" THEN "accepted" ELSE "rejected"
Next == Resolve \/ (phase # "start" /\ UNCHANGED vars)
Spec == Init /\ [][Next]_vars /\ WF_vars(Resolve)
Confirmed == phase = "accepted" /\ write =>
             chosen = explicit /\ chosen # "" /\ chosen = confirmation
ReadOnly == phase = "accepted" /\ ~write => ~body /\ confirmation = ""
Precedence == phase # "start" =>
              chosen = CASE explicit # "" -> explicit
                       [] explicit = "" /\ environment # "" -> environment
                       [] OTHER -> saved
Terminates == <>(phase # "start")
====================================================================
