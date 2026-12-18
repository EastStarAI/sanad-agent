# Test Pruning

Read this reference only for a task that prunes, consolidates, or deletes existing tests. Normal test-writing follows the rules in [SKILL.md](../SKILL.md).

## Scope

Prune one area per change: one component, package, or feature directory. Split a change that touches several areas.

## Disposition Record

Give every test in the area exactly one disposition with one line of evidence:

- **Keep:** it protects a named defect or contract no other test protects.
- **Rewrite:** the protected contract stays, but the test is tautological, asserts its own mock, uses a snapshot as the only oracle, or is coupled to implementation detail.
- **Move:** the test belongs to another owner's test file.
- **Delete:** a stronger keeper already protects the same contract, or the test asserts nothing real.

Evidence is a concrete pointer (`file:line`, a failing assertion, or a break proof), never an opinion.

## Deletion Proof

Every Delete names one of:

1. The stronger keeper: `path/to/test.dart:LINE`, the remaining test that turns red when the protected behavior breaks.
2. A manual break proof: break the production line the deleted test claimed to cover, run the named keeper and observe it turn red, restore the line, and record both runs.

A Delete without one of these is invalid; keep the test instead.

## Protected Tests

Never delete any of these, even when they look redundant:

- incident regressions
- contract tests
- security or authorization tests
- migration or storage-format tests
- protocol tests
- release tests

Report suspected duplication inside these categories as a finding rather than deleting it.

## Baseline-Failing Tests

A test that already fails before the change is a finding, never a deletion. Record the failure, name the owning owner, and leave the test in place.
