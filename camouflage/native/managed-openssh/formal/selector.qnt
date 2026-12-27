// SPDX-License-Identifier: BSD-2-Clause
// One invocation per attempt. The caller's role can change on the next attempt.
// Package metadata can change independently of the executable bytes.
module selector {
  pure val roles = Set("client", "server")
  pure val versions = Set("qualified", "pending", "other")
  // "ioError" means an exact reply followed by a failed read instead of EOF.
  // "failed" includes a failed process, short, or overlong output.
  pure val replies = Set("complete", "ioError", "failed")

  pure val initial = {
    phase: "idle", role: "none", initialVersion: "none", version: "none",
    first: "none", last: "none", stock: false, payload: false, executable: false,
    result: "none"
  }
  var s: { phase: str, role: str, initialVersion: str, version: str,
           first: str, last: str, stock: bool, payload: bool, executable: bool,
           result: str }

  action init = s' = initial
  pure def fallback(role) = if (role == "server") "stock" else "stop"
  pure def accepts(version, reply, requireEOF) =
    version == "qualified" and (reply == "complete" or (not(requireEOF) and reply == "ioError"))

  action start(role, version, reply, requireEOF) = all {
    s.phase == "idle" or s.phase == "done",
    val ok = accepts(version, reply, requireEOF)
    s' = { ...initial, role: role, initialVersion: version, version: version, first: reply,
           phase: if (ok) "hash" else "done",
           result: if (ok) "none" else fallback(role) },
  }

  action change(version) = all {
    s.phase == "hash" or s.phase == "ready",
    s' = { ...s, version: version },
  }

  action checkFiles(stock, payload) = all {
    s.phase == "hash",
    s' = { ...s, stock: stock, payload: payload,
           phase: if (stock and payload) "ready" else "done",
           result: if (stock and payload) "none" else fallback(s.role) },
  }

  // Linearization point for this model: final package observation. The
  // payload descriptor is pinned. Updates after this observation are outside it.
  action dispatch(reply, executable, recheck, requireEOF) = all {
    s.phase == "ready",
    val ok = not(recheck) or accepts(s.version, reply, requireEOF)
    s' = { ...s, phase: "done", last: if (recheck) reply else "none",
           executable: executable,
           result: if (ok and executable) "managed" else fallback(s.role) },
  }

  action advance(recheck, requireEOF) = any {
    nondet role = roles.oneOf()
    nondet version = versions.oneOf()
    nondet reply = replies.oneOf()
    start(role, version, reply, requireEOF),
    nondet version = versions.oneOf()
    change(version),
    nondet stock = Bool.oneOf()
    nondet payload = Bool.oneOf()
    checkFiles(stock, payload),
    nondet reply = replies.oneOf()
    nondet executable = Bool.oneOf()
    dispatch(reply, executable, recheck, requireEOF),
  }
  action step = advance(true, true)
  // Negative controls isolate the two original decisions.
  action staleStep = advance(false, true)
  action readErrorStep = advance(true, false)

  val managed = s.result == "managed"
  val currentVersion = managed implies (s.initialVersion == "qualified" and s.version == "qualified")
  val completeQueries = managed implies (s.first == "complete" and s.last == "complete")
  val verifiedFiles = managed implies (s.stock and s.payload and s.executable)
  val clientStops = (s.phase == "done" and s.role == "client" and not(managed))
    implies s.result == "stop"
  val serverFallsBack = (s.phase == "done" and s.role == "server" and not(managed))
    implies s.result == "stock"
  val qualifiedRuns = all {
    s.phase == "done", s.initialVersion == "qualified", s.version == "qualified",
    s.first == "complete", s.last == "complete", s.stock, s.payload, s.executable,
  } implies managed
  val safety = currentVersion and completeQueries and verifiedFiles and clientStops and serverFallsBack

  run clientRecoveryTest = init
    .then(start("client", "qualified", "complete", true))
    .then(change("other"))
    .then(checkFiles(true, true))
    .then(dispatch("complete", true, true, true))
    .expect(s.result == "stop")
    .then(start("client", "qualified", "complete", true))
    .then(checkFiles(true, true))
    .then(dispatch("complete", true, true, true))
    .expect(managed)

  run serverRecoveryTest = init
    .then(start("server", "qualified", "complete", true))
    .then(checkFiles(true, true))
    .then(dispatch("ioError", true, true, true))
    .expect(s.result == "stock")
    .then(start("server", "qualified", "complete", true))
    .then(checkFiles(true, true))
    .then(dispatch("complete", true, true, true))
    .expect(managed)
}
