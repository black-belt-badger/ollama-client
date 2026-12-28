module Stream {
  // A progress token includes the decision its callback will return.
  pure val tokens = Set("Blank", "Continue", "Stop", "Terminal", "Malformed", "Oversized")
  pure val histories = Set(List())
    .union(tokens.map(a => [a]))
    .union(tuples(tokens, tokens).map(((a, b)) => [a, b]))
    .union(tuples(tokens, tokens, tokens).map(((a, b, c)) => [a, b, c]))

  pure def partitions(rs: List[str]): Set[List[List[str]]] =
    if (rs.length() == 0) Set([])
    else if (rs.length() == 1) Set([rs])
    else if (rs.length() == 2) Set([rs], [[rs[0]], [rs[1]]])
    else Set([rs], [[rs[0]], [rs[1], rs[2]]], [[rs[0], rs[1]], [rs[2]]],
      [[rs[0]], [rs[1]], [rs[2]]])

  type State = {
    history: List[str], unterminated: bool,
    unread: List[List[str]], buffer: List[str], eof: bool,
    events: List[str], result: str,
  }
  var s: State

  action init = {
    nondet rs = histories.oneOf()
    nondet chunks = partitions(rs).oneOf()
    // A size violation is already detected while framing the input chunk.
    nondet residual = (if (rs.length() == 0 or rs[rs.length() - 1] == "Oversized")
      Set(false) else Set(false, true)).oneOf()
    s' = {
      history: rs, unterminated: residual, unread: chunks, buffer: [], eof: false,
      events: [], result: "Reading",
    }
  }

  // At EOF, finishFraming releases a final residual to the usual handler.
  pure def requestChunk(r: State): State =
    if (r.unread.length() == 0)
      r.with("eof", true).with("events", r.events.append("EOF"))
    else r.with("unread", r.unread.tail()).with("buffer", r.unread.head())
      .with("events", r.events.append("Read"))

  pure def consume(r: State): State = {
    val record = r.buffer.head()
    val rest = r.with("buffer", r.buffer.tail())
    val decoded = r.events.append("Decode")
    if (record == "Oversized") rest.with("result", "LimitExceeded")
    else if (record == "Blank") rest
    else if (record == "Malformed") rest.with("events", decoded).with("result", "MalformedResponse")
    else if (record == "Terminal") rest.with("events", decoded.append("Final")).with("result", "Completed")
    else rest.with("events", decoded.append(record))
      .with("result", if (record == "Stop") "Stopped" else "Reading")
  }

  val needsEOF = s.unterminated and s.unread.length() == 0 and s.buffer.length() == 1 and not(s.eof)
  action step = s' =
    if (s.result != "Reading") s
    else if (s.eof and s.buffer.length() == 0) s.with("result", "IncompleteStream")
    else if (s.buffer.length() == 0 or needsEOF) requestChunk(s)
    else consume(s)

  // Mutant: a stopped loop dispatches one more buffered terminal.
  action faultyStep = any {
    step,
    all {
      s.result == "Stopped", s.buffer.length() > 0, not(needsEOF), s.buffer.head() == "Terminal",
      s' = consume(s),
    },
  }

  // No later event, even a decode without a callback, may follow either decision.
  val noLaterWork = s.events.indices().forall(i =>
    not(Set("Stop", "Final").contains(s.events[i])) or i + 1 == s.events.length())

  pure def count(events: List[str], event: str): int =
    events.indices().filter(i => events[i] == event).size()

  val exclusive = and {
    count(s.events, "Stop") == (if (s.result == "Stopped") 1 else 0),
    count(s.events, "Final") == (if (s.result == "Completed") 1 else 0),
  }

  // Independent of the reader state: the first decisive token fixes the outcome.
  pure def passes(token: str): bool = token == "Blank" or token == "Continue"
  val prefix = s.history.indices().filter(i =>
    s.history.indices().forall(j => j >= i or passes(s.history[j])))
  val expected = {
    val decisive = prefix.filter(i => not(passes(s.history[i])))
    if (decisive.size() == 0) "IncompleteStream"
    else if (decisive.exists(i => s.history[i] == "Stop")) "Stopped"
    else if (decisive.exists(i => s.history[i] == "Terminal")) "Completed"
    else if (decisive.exists(i => s.history[i] == "Malformed")) "MalformedResponse"
    else "LimitExceeded"
  }

  val outcome = s.result == "Reading" or and {
    s.result == expected,
    count(s.events, "EOF") == (if (s.eof) 1 else 0),
    count(s.events, "Continue") == prefix.filter(i => s.history[i] == "Continue").size(),
    count(s.events, "Decode") == prefix.filter(i =>
      not(Set("Blank", "Oversized").contains(s.history[i]))).size(),
    s.eof == (expected == "IncompleteStream" or
      (s.unterminated and prefix.size() == s.history.length())),
  }

  // Each denied observation must be reachable through the unmodified step.
  val noBufferedStop = not(s.result == "Stopped" and s.buffer == ["Terminal"] and s.unread == [["Malformed"]])
  val noCompletion = not(s.result == "Completed" and s.buffer == ["Malformed"] and s.unread == [["Terminal"]])
  val noMalformed = not(s.result == "MalformedResponse" and s.buffer == ["Terminal"] and s.unread == [["Terminal"]])
  val noIncomplete = not(s.history == ["Continue"] and s.result == "IncompleteStream" and not(s.unterminated))
  val noResidual = not(s.history == ["Continue", "Terminal"] and s.eof and s.result == "Completed")
}
