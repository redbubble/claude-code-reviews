# What the earlier reviews of a pull request cost, for the cost line's total. Input: the pull
# request's issue comments as `gh api --paginate --slurp` gives them (an array of pages). $id is
# this run's review comment, left out; $marker is the cost line's marker. Each earlier review
# comment from the action's bots that has the marker gives the dollar figure of the cost line after
# it: the rounded figure it showed, so the total is an estimate too. A review without a cost line
# (one that failed before it, or ran before the cost line existed) adds nothing. Output: a number,
# 0 when there are none.
[ add // []
  | .[]
  | select(.user.login == "github-actions[bot]" or .user.login == "claude[bot]")
  | select(.id != $id)
  | .body
  | select(type == "string" and contains($marker))
  | (split($marker) | last)
  | capture("Review cost: about \\$(?<usd>[0-9]+(\\.[0-9]+)?)")?
  | .usd | tonumber
] | (add // 0) + 0
