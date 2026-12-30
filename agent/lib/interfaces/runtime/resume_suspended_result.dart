/// Outcome of one attempt to resume a restored suspended session request.
enum ResumeSuspendedResult {
  claimed,
  alreadyResuming,
  missing,
  restartDraining,
  unsafeCheckpoint,
}
