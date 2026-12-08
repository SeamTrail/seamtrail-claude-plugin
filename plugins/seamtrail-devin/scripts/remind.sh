#!/bin/sh
# SeamTrail · the save reminder, in the Devin CLI (SEAM-215; the Claude Code plugin's remind.sh, same words; founder 2026-11-01:
# "yes do all six"). When the last turn of a chat with a SeamTrail project saved nothing (stop.sh noted it on this
# computer), message.sh hands what this prints to the agent, once, beside the person's new message: remember what that
# turn decided, learned or blocked — into that project, named — and otherwise say nothing about it. A chat saves only
# into its own project (SEAM-228), so a note about another project goes to the person, never into that project. Two
# projects matched (an older SeamTrail): the agent tells from the conversation, or leaves the project out and SeamTrail
# picks it or asks back (SEAM-219). A note older than about a day is dropped. No chat text is sent anywhere by this.
# Called with the plugin's data folder and the chat id.

data="$1"
session="$2"
[ -n "$data" ] && [ -n "$session" ] || exit 0

# SEAM-410 (founder 2026-12-08: "yes build step 2"): what the last answer made with a link (made.sh noted it after each
# step) — the agent asks its person once whether to keep it in the chat's SeamTrail project. Each link once; only in a
# chat with a project; never in a chat with SeamTrail off.
if [ -s "$data/made-new-$session" ]; then
  mproject=$(sed -n '1p' "$data/project-$session" 2>/dev/null)
  mname=$(sed -n '2p' "$data/project-$session" 2>/dev/null)
  case "$mproject" in
    "" | ask | *[!0-9a-fA-F-]*) ;;
    *)
      if [ ! -f "$data/off-$session" ]; then
        mlinks=$(head -3 "$data/made-new-$session" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')
        case "$mname" in *[!A-Za-z0-9\ _.,:\(\)-]* | "") mwhere="this chat's SeamTrail project" ;; *) mwhere="the SeamTrail project \"$mname\"" ;; esac
        printf '%s\n' "SeamTrail: in your last answer you made something with a link: $mlinks. Ask your person once whether to keep it in $mwhere; on yes, call keep_links_and_choices with it, together with the choices you made by yourself that nobody asked for. If they say no, never ask about it again."
      fi
      ;;
  esac
  rm -f "$data/made-new-$session"
fi
find "$data" -name 'remind-*' -mtime +1 -exec rm -f {} + 2>/dev/null
[ -f "$data/remind-$session" ] || exit 0
rm -f "$data/remind-$session"
[ -f "$data/project-$session" ] || exit 0

project=$(sed -n '1p' "$data/project-$session")
name=$(sed -n '2p' "$data/project-$session")
what="If in your last turn your person decided something, learned a fact, hit or cleared a blocker, raised a risk, asked an open question or changed a status"
# SEAM-215 (founder 2026-10-23: "yes"): which kind a note is — the same words as SeamTrail's remember tool (KIND_GUIDE).
how="one note per thing (split a mixed sentence: an approval and a launch are two notes), each one plain sentence with kind and subject (the ticket key). decision = a choice a person made that could have gone another way (an approval too): who, what and because; never your own choice until your person agrees. status = where the work stands: built, merged, deployed, live, a ticket moved (your own build steps go here). fact = true whatever anyone chooses: how a tool works, a measured number, what the code or a doc says now. blocker = what stops the work now. risk = what may go wrong. question = open, for someone to answer"
quiet="Your last answer was shown to your person: never repeat it. If none of that happened, do not mention this reminder; just answer the new message."
if [ "$project" = "ask" ]; then
  printf '%s\n' "SeamTrail: nothing was saved in your last turn. $what, call the SeamTrail remember tool now: $how. This folder belongs to more than one SeamTrail project: pass the projectId the conversation shows; if you cannot tell, leave it out and SeamTrail picks it, or answers with a short list to choose from. $quiet"
else
  # A project picked during the chat (picked.sh) is known by its id only. SeamTrail sends a name with a quote or a letter
  # outside English in JSON's codes, meant for JSON: this is plain text, so then the id alone goes.
  label=""
  case "$name" in *\\*) name="" ;; esac
  [ -n "$name" ] && label=" (the project “$name”)"
  printf '%s\n' "SeamTrail: nothing was saved in your last turn. $what, call the SeamTrail remember tool now with projectId $project$label: $how. This chat saves only into that project: if something belongs to another project, tell your person instead (they can switch this chat's project). $quiet"
fi
exit 0
