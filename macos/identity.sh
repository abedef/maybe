# Who the app is signed as. This is the only place that holds these three values. None of them is a secret.
#
# They are temporary: the owner's own team is waiting for Apple's approval. To switch, change them here, make a new
# app integration in the Claude Console for the new team and bundle ID (platform.claude.com/keys/app-integrations),
# then run ./setup-signing.sh. The ledger and its chats are in "Application Support/Perhaps", which is not named
# after the bundle ID, so they stay where they are. The iCloud container is, so each Mac stops syncing, keeps its whole
# ledger, and uploads or joins again when iCloud is turned back on in Settings. Only preferences, such as having turned
# Claude on, start over.
TEAM_ID=7E267VMMW7
BUNDLE_ID=ca.abedef.perhaps
CLAUDE_CLIENT_ID=clid_01CWYA9YLGN2ydPygzaLwXja
