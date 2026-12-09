# Which browser and tab a browser_open receipt names.
#
# browser_open returns a receipt before it knows the browser's key or its tab:
# a listing on that path could only be bounded by a timeout, and a timeout
# would describe a pane that already exists. So the caller lists, and this file
# is the one place that decides what the listing is allowed to mean. It reads a
# `terminal-browser ls --all --json` listing on stdin and prints exactly one
# object:
#
#   {"ok":true,"browser":KEY,"tab":ID,"target":TARGETID}
#   {"ok":false,"reason":REASON}
#
# REASON is one of
#   wrong_pane        no browser reports the pane the receipt named
#   no_browser        an ephemeral client holds no browser at all
#   ambiguous_browser more than one does, or (ephemeral) more than one browser
#                     exists in the private client
#   no_key            the browser has no key to address it by
#   no_ready_tab      the browser's one tab is missing an id or a targetId yet
#   ambiguous_tab     the browser has more than one tab
#
# The tab is judged on the count first: a browser with two tabs, one ready and
# one still starting, names nothing this receipt can be said to have opened, so
# it is ambiguous rather than a pick of the ready one.
#
# Arguments:
#   --arg block BLOCK  the pane the receipt named. Pass an empty string for an
#                      ephemeral session: its private client holds one browser,
#                      so there is no pane to match.
#
#   jq -f extensions/rex-ladybird/select-browser-tab.jq --arg block "$block" listing.json
#
# That path is relative to the repository root, as is every other path in the
# README that points at this file.
#
# Nothing here retries, focuses, guesses a default tab, or opens anything: zero
# matches and several are both reported as such, and a caller that wants a
# ready tab lists again. Written for jq 1.6, which is what macOS ships.

def browsers:
  (.browsers | if type == "array" then . else [] end);

def pane_id:
  (.pane | if type == "object" then .pane else null end);

def tabs:
  (.tabs | if type == "array" then . else [] end);

def has_key:
  (.key | type) == "string" and (.key | length) > 0;

# The id the CLI takes is a number or a non-empty string. An empty string is a
# tab that has not been named yet, so it is not an id.
def has_id:
  ((.id | type) == "number") or ((.id | type) == "string" and (.id | length) > 0);

def has_target:
  (.targetId | type) == "string" and (.targetId | length) > 0;

# A tab is ready when it can be addressed twice over: the id the CLI takes and
# the target it actually drives. One without the other is a tab still starting.
def ready:
  has_id and has_target;

browsers
| [.[] | select($block == "" or pane_id == $block)] as $matching
| if ($matching | length) == 0 then
    {ok: false, reason: (if $block == "" then "no_browser" else "wrong_pane" end)}
  elif ($matching | length) > 1 then {ok: false, reason: "ambiguous_browser"}
  elif ($matching[0] | has_key | not) then {ok: false, reason: "no_key"}
  else
    $matching[0] as $browser
    | [$browser | tabs[]] as $all
    # Exactly one tab, or nothing is picked: a second tab, ready or not, makes
    # the receipt's page a guess.
    | if ($all | length) == 0 then {ok: false, reason: "no_ready_tab"}
      elif ($all | length) > 1 then {ok: false, reason: "ambiguous_tab"}
      elif ([$all[0] | select(ready)] | length) == 0 then {ok: false, reason: "no_ready_tab"}
      else {ok: true, browser: $browser.key, tab: $all[0].id, target: $all[0].targetId}
      end
  end
