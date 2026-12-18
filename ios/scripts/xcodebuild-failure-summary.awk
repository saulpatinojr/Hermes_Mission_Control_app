# Picks the few lines of an xcodebuild log that explain a failure:
# assertion failures first, then errors, crashes and timeouts, then the last
# tests that started, the executed-tests summary and the final two lines.
# At most nine lines, each printed once. Used by ci-xcodebuild.sh.
function emit(line) {
  if (line != "" && !(line in emitted) && total < 9) {
    print line
    emitted[line] = 1
    total++
  }
}
{
  lower = tolower($0)
  if (lower ~ /test case .* started/) {
    startIndex = (startIndex % 3) + 1
    starts[startIndex] = $0
    if (startCount < 3) startCount++
  }
  if ($0 !~ /^[[:space:]]*$/) {
    if (tailCount == 0) {
      lastLine = $0
    } else {
      previousLine = lastLine
      lastLine = $0
    }
    if (tailCount < 2) tailCount++
  }
  if (lower ~ /^executed [0-9]+ tests?,/) executedSummary = $0
  assertionFailure = lower ~ /xctassert|assertion (failed|failure)|assertionfailure|test case .* failed/
  priorityFailure = lower ~ /error:|crash|fatal error|signal|restarting after unexpected exit|failed to launch|timed out|timeout|exceeded execution time allowance|testing failed|test failed|xcodebuild: error/
  if (lower ~ /executed / && lower ~ /[1-9][0-9]* failures?/) priorityFailure = 1
  if (assertionFailure) {
    assertionCount++
    assertions[assertionCount] = $0
  } else if (priorityFailure) {
    priorityCount++
    priorities[priorityCount] = $0
  }
}
END {
  for (i = 1; i <= assertionCount && total < 5; i++) emit(assertions[i])
  for (i = 1; i <= priorityCount && total < 5; i++) emit(priorities[i])
  firstStart = startCount < 3 ? 1 : (startIndex % 3) + 1
  for (offset = 0; offset < startCount; offset++) {
    slot = ((firstStart + offset - 1) % 3) + 1
    emit(starts[slot])
  }
  emit(executedSummary)
  if (tailCount == 2) {
    emit(previousLine)
    emit(lastLine)
  } else if (tailCount == 1) emit(lastLine)
}
