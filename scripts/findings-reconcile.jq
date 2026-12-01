# Checks the findings record ($rec) against the placeholders in this run's inline comments.
# Input: the comments' bodies, as an array of strings, read before the markers replace the
# placeholders. Output: {missing, extra}, each a list of finding IDs. missing: inline findings
# in the record whose placeholder no comment has. extra: placeholders with no inline finding in
# the record, whether the ID isn't in it or the record says the finding is in the summary.
([$rec[0].findings[] | select(.location == "inline") | .id]) as $inline
| ([.[] | scan("\\[//\\]: # \\(claude-finding (F[1-9][0-9]*)\\)") | .[0]] | unique) as $found
| {missing: ($inline - $found), extra: ($found - $inline)}
