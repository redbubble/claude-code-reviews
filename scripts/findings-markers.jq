# Replaces each finding placeholder in a review comment's body, [//]: # (claude-finding F1), with
# the full marker, <!-- claude-finding id=F1 sev=medium cat=bug sha=<head_sha> -->. Severity and
# category come from the validated findings record ($rec), the SHA from the GitHub context ($sha).
# A placeholder whose ID isn't in the record stays as it is. Input: {id, body}; output: the body.
($rec[0].findings | map({key: .id, value: .}) | from_entries) as $f
| .body
| gsub("\\[//\\]: # \\(claude-finding (?<id>F[1-9][0-9]*)\\)";
    if $f[.id] then "<!-- claude-finding id=\(.id) sev=\($f[.id].severity) cat=\($f[.id].category) sha=\($sha) -->"
    else "[//]: # (claude-finding \(.id))" end)
