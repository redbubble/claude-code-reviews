# Says whether a failed review step only failed for the findings record. Input: the review's
# execution file, from claude-code-action. $out: the step's structured_output. Prints
# record_missing when Claude finished the review without returning the record: a result of
# error_max_structured_output_retries, or of success with no structured output. Otherwise
# failed, with the result. Depends on claude-code-action's result strings: check them when
# updating it.
([.[] | select(.type == "result")] | last) as $r
| if $r == null then "failed"
  elif $r.subtype == "error_max_structured_output_retries" then "record_missing"
  elif $r.subtype == "success" and $r.is_error == false and $out == "" then "record_missing"
  else "failed (result: \($r.subtype) \($r.is_error))"
  end
