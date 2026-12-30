# Adds a marker for each finding the record ($rec) says is in the summary to the end of this
# run's summary comment, as the inline comments have theirs:
# <!-- claude-finding id=F4 label=nit cat=docs sha=<head_sha> -->, with the SHA from the GitHub
# context ($sha). A finding whose marker is already there isn't added again, so a second pass
# changes nothing. One about the pull request's description (no file) gets none: a marker in a
# summary counts as an open finding for as long as the pull request is open, and each review reads
# the description again. Input: {id, body}; output: the body.
.body as $body
| [$rec[0].findings[] | select(.location == "summary" and .file != null)
    | . as $f | select($body | contains("<!-- claude-finding id=\($f.id) ") | not)
    | "<!-- claude-finding id=\(.id) label=\(.label) cat=\(.category) sha=\($sha) -->"] as $add
| if $add == [] then $body else $body + "\n\n" + ($add | join("\n")) end
