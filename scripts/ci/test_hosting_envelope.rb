#!/usr/bin/env ruby
# frozen_string_literal: true

# Guard for the D30 hosted-CI envelope across Public CI and the called macOS suite.
#
# The safe public-repository envelope is at most eight concurrent jobs and at
# most two concurrent macOS jobs at any point in a run. Public CI sequences its
# jobs into dependency stages; this test computes each job's worst-case matrix
# concurrency (full matrix, capped by strategy.max-parallel), groups jobs by
# dependency stage, and fails when any stage can exceed the ceiling. The called
# macOS workflow is checked the same way, and the reusable call must be the
# final CI stage after every other CI job (including its macOS lanes) so the
# called suite never overlaps CI work on the daily schedule.
#
# Two ordering invariants are asserted besides the ceilings: only the aggregate
# may need the protected-label job (so re-running a label re-runs no lane), and
# no job except the aggregate may use `always()` (GitHub keeps a job whose
# condition is still true after a cancel request, which would let a superseded
# pull-request run keep working).
#
# Usage: scripts/ci/test_hosting_envelope.rb
# Exit:  0 every global invariant holds, 1 an invariant is missing.

require 'json'
require 'yaml'

ROOT = File.expand_path('../..', __dir__)
CI_PATH = File.join(ROOT, '.github/workflows/ci.yml')
MACOS_PATH = File.join(ROOT, '.github/workflows/macos-full-suite.yml')
MAX_JOBS = 8
MAX_MACOS = 2

def load_jobs(path)
  document = YAML.safe_load(File.read(path), aliases: true)
  jobs = document['jobs']
  abort "hosting envelope: #{path} has no jobs mapping" unless jobs.is_a?(Hash)
  jobs
end

def needs_of(job)
  needs = job['needs']
  needs.is_a?(Array) ? needs : [needs].compact
end

def looks_like_os_values?(values)
  values.is_a?(Array) && !values.empty? &&
    values.all? { |value| value.to_s.match?(/\A(?:macos|ubuntu|windows)-/) }
end

def matrix_values(value)
  case value
  when Array
    value
  when String
    match = value.match(/fromJSON\(.*&&\s*'(\[.*?\])'\s*\|\|/m)
    abort "hosting envelope: unrecognized matrix expression #{value.inspect}" unless match
    JSON.parse(match[1])
  else
    abort "hosting envelope: unrecognized matrix value #{value.inspect}"
  end
end

# Returns the worst-case active jobs and active macOS jobs for one job when the
# full matrix is selected. A non-matrix job is one job on its declared runner.
def job_concurrency(job)
  matrix = job.dig('strategy', 'matrix')
  unless matrix.is_a?(Hash)
    runs_on = job['runs-on'].to_s
    return { jobs: 1, macos: runs_on.start_with?('macos-') ? 1 : 0 }
  end

  dimensions = matrix.map { |_name, value| matrix_values(value) }
  total = dimensions.reduce(1) { |product, values| product * values.length }
  os_dimension = dimensions.find { |values| looks_like_os_values?(values) }
  macos_entries =
    if os_dimension
      os_count = os_dimension.count { |value| value.to_s.start_with?('macos-') }
      dimensions.reduce(os_count) do |product, values|
        values.equal?(os_dimension) ? product : product * values.length
      end
    elsif job['runs-on'].to_s.start_with?('macos-')
      total
    else
      0
    end

  max_parallel = job.dig('strategy', 'max-parallel')
  active = max_parallel ? [total, max_parallel].min : total
  active_macos = [macos_entries, active].min
  { jobs: active, macos: active_macos }
end

def stages(jobs)
  depth_cache = {}
  depth = lambda do |name, stack = []|
    return depth_cache[name] if depth_cache.key?(name)
    abort "hosting envelope: dependency cycle at #{name}" if stack.include?(name)
    job = jobs.fetch(name)
    dependencies = needs_of(job)
    value = dependencies.empty? ? 0 : 1 + dependencies.map { |dep| depth.call(dep, stack + [name]) }.max
    depth_cache[name] = value
  end
  jobs.each_key { |name| depth.call(name) }
  depth_cache
end

def stage_totals(jobs, concurrency)
  by_stage = Hash.new { |hash, key| hash[key] = { jobs: 0, macos: 0, names: [] } }
  stages(jobs).each do |name, stage|
    entry = concurrency.fetch(name)
    by_stage[stage][:jobs] += entry[:jobs]
    by_stage[stage][:macos] += entry[:macos]
    by_stage[stage][:names] << name
  end
  by_stage
end

def ancestors(jobs, name, seen = [])
  needs_of(jobs.fetch(name)).each do |dep|
    next if seen.include?(dep)
    seen << dep
    ancestors(jobs, dep, seen)
  end
  seen
end

failures = []
check = lambda do |condition, message|
  failures << message unless condition
end

ci = load_jobs(CI_PATH)
macos = load_jobs(MACOS_PATH)

%w[agent-tests client-tests].each do |name|
  job = ci[name]
  check.call(job.is_a?(Hash) && job.dig('strategy', 'max-parallel') == 4,
             "#{name} must run all four shards at once (max-parallel: 4)")
end

# Re-running the protected-label job must restart nothing but the aggregate, so
# no lane may depend on it. The aggregate must keep it: the protected-label
# check is part of the required check.
sensitive_dependents = ci.select { |_name, job| needs_of(job).include?('sensitive-review') }.keys.sort
check.call(sensitive_dependents == ['all-required'],
           'sensitive-review must be needed by all-required and by nothing else; ' \
           "needed by: #{sensitive_dependents.empty? ? 'nothing' : sensitive_dependents.join(', ')}")

# GitHub starts a job whose condition is still true after a cancel request, so
# `always()` keeps a superseded pull-request run working. No job except the
# aggregate may use it in any spelling, the aggregate keeps it so a skipped
# required check still reports, and every lane must run on `!cancelled()`.
# A lane is a needs-driven CI job; the entry jobs (classify, history) and the
# called reusable workflow are not lanes.
lanes = ci.reject do |name, job|
  %w[all-required macos-full-suite].include?(name) || needs_of(job).empty?
end
ci.each do |name, job|
  condition = job['if'].to_s
  if name == 'all-required'
    check.call(condition.include?('always()'),
               'all-required must keep always() so a skipped required check still reports')
    next
  end
  check.call(!condition.match?(/always/i),
             "#{name} must not use always() in any spelling so a cancelled run stops")
end
lanes.each_key do |name|
  check.call(ci[name]['if'].to_s.include?('!cancelled()'),
             "#{name} is a lane but does not use !cancelled(), so it would survive a cancel request")
end

# The called workflow's own stages: gate (Ubuntu), sharded agent tests (macOS,
# max two), then isolated suites (macOS, max two, after agent-tests).
macos_totals = stage_totals(macos, macos.transform_values { |job| job_concurrency(job) })
macos_totals.each do |stage, entry|
  check.call(entry[:jobs] <= MAX_JOBS,
             "macos-full-suite stage #{stage} can run #{entry[:jobs]} concurrent jobs (#{entry[:names].join(', ')}), above #{MAX_JOBS}")
  check.call(entry[:macos] <= MAX_MACOS,
             "macos-full-suite stage #{stage} can run #{entry[:macos]} concurrent macOS jobs (#{entry[:names].join(', ')}), above #{MAX_MACOS}")
end

macos_max = {
  jobs: macos_totals.values.map { |entry| entry[:jobs] }.max,
  macos: macos_totals.values.map { |entry| entry[:macos] }.max
}

ci_concurrency = ci.transform_values do |job|
  if job.key?('uses')
    # The reusable call runs the called workflow's stages and no CI job may
    # overlap it (asserted below), so its active fan-out is the called maximum.
    macos_max
  else
    job_concurrency(job)
  end
end

ci_totals = stage_totals(ci, ci_concurrency)
ci_totals.sort.each do |stage, entry|
  check.call(entry[:jobs] <= MAX_JOBS,
             "ci stage #{stage} can run #{entry[:jobs]} concurrent jobs (#{entry[:names].join(', ')}), above #{MAX_JOBS}")
  check.call(entry[:macos] <= MAX_MACOS,
             "ci stage #{stage} can run #{entry[:macos]} concurrent macOS jobs (#{entry[:names].join(', ')}), above #{MAX_MACOS}")
end

# ---- Stage barriers -------------------------------------------------------
# A stage total is meaningful only when every job of an earlier stage must
# finish before each job of a later one starts. `sensitive-review` is the one
# named exception: it feeds only the aggregate, is one job of a few seconds,
# and starts with the analyzers. Any other overlapping pair is not exempted;
# its jobs are counted together so the reported maximum stays honest.
stage_of = stages(ci)
by_stage = Hash.new { |hash, key| hash[key] = [] }
stage_of.each { |name, stage| by_stage[stage] << name }
overlapping = []
by_stage.keys.sort.combination(2) do |earlier, later|
  by_stage[earlier].each do |first|
    next if first == 'sensitive-review'
    by_stage[later].each do |second|
      overlapping << [first, second] unless ancestors(ci, second).include?(first)
    end
  end
end

# Jobs connected by an overlap are counted together, because they can be
# active at the same time.
parent = {}
find = lambda do |name|
  parent[name] ||= name
  while parent[name] != name
    parent[name] = parent[parent[name]]
    name = parent[name]
  end
  name
end
overlapping.each do |first, second|
  root_first = find.call(first)
  root_second = find.call(second)
  parent[root_first] = root_second unless root_first == root_second
end
grouped = Hash.new { |hash, key| hash[key] = [] }
overlapping.flatten.uniq.each { |name| grouped[find.call(name)] << name }
overlap_totals = grouped.values.map do |names|
  names = names.sort
  {
    jobs: names.sum { |name| ci_concurrency.fetch(name)[:jobs] },
    macos: names.sum { |name| ci_concurrency.fetch(name)[:macos] },
    names: names
  }
end
overlap_totals.each do |entry|
  check.call(entry[:jobs] <= MAX_JOBS,
             "overlapping jobs #{entry[:names].join(' + ')} can run #{entry[:jobs]} at once, above #{MAX_JOBS}")
  check.call(entry[:macos] <= MAX_MACOS,
             "overlapping jobs #{entry[:names].join(' + ')} can run #{entry[:macos]} macOS jobs at once, above #{MAX_MACOS}")
end
ci_max = {
  jobs: (ci_totals.values.map { |entry| entry[:jobs] } + overlap_totals.map { |entry| entry[:jobs] }).max,
  macos: (ci_totals.values.map { |entry| entry[:macos] } + overlap_totals.map { |entry| entry[:macos] }).max
}

# The scheduled reusable macOS suite must be the final CI stage, after every
# other CI job and specifically after CI's own macOS lanes, so its two macOS
# jobs never overlap CI's macOS jobs.
suite_job = ci['macos-full-suite']
check.call(suite_job && suite_job['uses'] == './.github/workflows/macos-full-suite.yml',
           'ci.yml must call macos-full-suite.yml as a reusable job')
check.call(suite_job && suite_job['if'].to_s.include?("github.event_name == 'schedule'") &&
           suite_job['if'].to_s.include?("github.repository == 'EastStarAI/sanad-agent'"),
           'the reusable macOS suite job must remain canonical-repository schedule-only')
suite_ancestors = ancestors(ci, 'macos-full-suite')
%w[cli-automation native-stt sanad-dev-platforms].each do |lane|
  check.call(suite_ancestors.include?(lane),
             "the reusable macOS suite must need #{lane} so scheduled macOS work does not overlap")
end
# `sensitive-review` is deliberately decoupled: only the aggregate needs it now
# (re-running a protected label must restart nothing else), and it runs one
# Ubuntu job in the first stage, so it owns no macOS runner that could overlap
# the suite. Every other CI job must remain an ancestor.
expected_ancestors = ci.keys - %w[macos-full-suite all-required sensitive-review]
missing_ancestors = expected_ancestors - suite_ancestors
check.call(missing_ancestors.empty?,
           "the reusable macOS suite must run after every other CI job; missing ancestors: #{missing_ancestors.join(', ')}")

if failures.empty?
  ci_summary = ci_totals.sort.map { |stage, entry| "s#{stage}=#{entry[:jobs]}/#{entry[:macos]}mac" }.join(' ')
  macos_summary = macos_totals.sort.map { |stage, entry| "s#{stage}=#{entry[:jobs]}/#{entry[:macos]}mac" }.join(' ')
  overlap_summary = overlap_totals.map { |entry| "#{entry[:names].join('+')}=#{entry[:jobs]}/#{entry[:macos]}mac" }
  puts "Hosting envelope checks passed (<=#{MAX_JOBS} jobs and <=#{MAX_MACOS} macOS per stage; " \
       "max #{ci_max[:jobs]} jobs/#{ci_max[:macos]} macOS; ci: #{ci_summary}; macos-suite: #{macos_summary}" \
       "#{overlap_summary.empty? ? '' : "; overlapping: #{overlap_summary.join(', ')}"})."
  exit 0
end

failures.each { |message| warn "hosting envelope: #{message}" }
exit 1
