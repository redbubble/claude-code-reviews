# When only the findings record is missing, claude-code-action heads the review comment "Claude
# encountered an error", as it fails the step. This says the review finished instead, keeping
# the time and the rest of the comment. Depends on claude-code-action's wording: check it when
# updating it. Input: {id, body}; output: the body.
.body
| sub("^\\*\\*Claude encountered an error after (?<t>[^*]+)\\*\\*"; "**Claude finished the review in \(.t)**")
| sub("^\\*\\*Claude encountered an error\\*\\*"; "**Claude finished the review**")
