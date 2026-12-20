#!/usr/bin/env ruby
# frozen_string_literal: true

# Guard for the D30 hosted-CI envelope in the two workflows that run the full matrix.
#
# The safe public-repository envelope is at most two concurrent macOS jobs and
# four concurrent full-matrix jobs. The Public CI full-matrix OS lanes and the
# macOS full suite cap their matrices and sequence the lanes that carry macOS
# work; this test parses the workflow documents so removing a cap or the
# ordering dependency fails before it reaches a fork or the hosted account.
#
# Usage: scripts/ci/test_hosting_envelope.rb
# Exit:  0 the caps are present and consistent, 1 an invariant is missing.

require 'yaml'

ROOT = File.expand_path('../..', __dir__)
CI_PATH = File.join(ROOT, '.github/workflows/ci.yml')
MACOS_PATH = File.join(ROOT, '.github/workflows/macos-full-suite.yml')

def load_jobs(path)
  document = YAML.safe_load(File.read(path), aliases: true)
  jobs = document['jobs']
  abort "hosting envelope: #{path} has no jobs mapping" unless jobs.is_a?(Hash)
  jobs
end

failures = []
check = lambda do |condition, message|
  failures << message unless condition
end

ci = load_jobs(CI_PATH)
macos = load_jobs(MACOS_PATH)

cli = ci['cli-automation']
native = ci['native-stt']
sanad = ci['sanad-dev-platforms']
check.call(cli.is_a?(Hash) && cli.dig('strategy', 'max-parallel') == 2,
           'CLI automation must cap its full-matrix fan-out at max-parallel: 2')
check.call(native.is_a?(Hash) && native.dig('strategy', 'max-parallel') == 1,
           'Native dictation must run its two macOS runners one at a time (max-parallel: 1)')
check.call(sanad.is_a?(Hash) && sanad.dig('strategy', 'max-parallel') == 1,
           'sanad-dev bootstrap must cap its full-matrix fan-out at max-parallel: 1')
sanad_needs = Array(sanad && sanad['needs'])
check.call(sanad_needs.include?('cli-automation'),
           'sanad-dev bootstrap must wait for cli-automation so macOS lanes do not overlap')
check.call(sanad && sanad['if'].to_s.include?('always()') &&
           sanad['if'].to_s.include?("needs.cli-automation.result == 'success' || needs.cli-automation.result == 'skipped'"),
           'sanad-dev bootstrap must still run after a skipped or successful cli-automation')

agent_tests = macos['agent-tests']
agent_isolated = macos['agent-isolated']
check.call(agent_tests.is_a?(Hash) && agent_tests.dig('strategy', 'max-parallel') == 2,
           'macOS full suite agent tests must cap concurrent jobs at max-parallel: 2')
check.call(agent_isolated.is_a?(Hash) && agent_isolated.dig('strategy', 'max-parallel') == 2,
           'macOS full suite isolated tests must cap concurrent jobs at max-parallel: 2')
isolated_needs = Array(agent_isolated && agent_isolated['needs'])
check.call(isolated_needs.include?('agent-tests'),
           'macOS full suite isolated tests must wait for agent-tests to stay within two macOS jobs')

if failures.empty?
  puts 'Hosting envelope checks passed (2 macOS jobs, 4 concurrent full-matrix jobs).'
  exit 0
end

failures.each { |message| warn "hosting envelope: #{message}" }
exit 1
