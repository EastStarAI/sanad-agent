#!/usr/bin/env ruby
# frozen_string_literal: true

# Fail when a scheduled workflow can run - and therefore fail - in a fork.
#
# A `schedule:` trigger fires in every fork, where the repository-bound release
# checks cannot succeed, so an unguarded timer fails on every tick forever.
# Every job of a workflow that declares a schedule must therefore carry the
# canonical-repository guard in its own `if:`.
#
# The workflow document is parsed instead of grepped. A guard written in a
# comment, or on a job that is not the one the timer starts, does not make a
# fork-safe workflow, and a schedule written in flow style is still a schedule.
#
# Usage: check_workflow_fork_guards.rb [workflows-dir]
# Exit:  0 every job of every scheduled workflow is guarded,
#        1 a scheduled workflow has a job without the guard,
#        2 the argument is not a directory.

require 'yaml'

GUARD = "github.repository == 'EastStarAI/sanad-agent'"
WORKFLOWS_DIR = ARGV[0] || '.github/workflows'

unless File.directory?(WORKFLOWS_DIR)
  warn "Not a workflows directory: #{WORKFLOWS_DIR}"
  exit 2
end

# `on` is a YAML 1.1 boolean, so an unquoted `on:` key arrives as `true`. A
# workflow may name its triggers as the whole `on:` value, as one entry of a
# list, or as a key of the trigger mapping.
def triggers(document)
  on_key = document.key?('on') ? 'on' : true
  return [] unless document.key?(on_key)

  case (value = document[on_key])
  when String then [value]
  when Array then value
  when Hash then value.keys
  else []
  end
end

failures = []

Dir.glob(File.join(WORKFLOWS_DIR, '*.{yml,yaml}')).sort.each do |path|
  begin
    document = YAML.safe_load(File.read(path), aliases: true)
  rescue Psych::SyntaxError => error
    failures << [path, "is not valid YAML: #{error.message.lines.first.to_s.strip}"]
    next
  end
  next unless document.is_a?(Hash)
  next unless triggers(document).map(&:to_s).include?('schedule')

  jobs = document['jobs']
  unless jobs.is_a?(Hash) && !jobs.empty?
    failures << [path, "declares a schedule but no job exists to guard #{GUARD}."]
    next
  end

  jobs.each do |name, job|
    condition = job.is_a?(Hash) ? job['if'].to_s : ''
    next if condition.include?(GUARD)

    failures << [path, "job '#{name}' must guard #{GUARD} so forks skip the timer."]
  end
end

failures.each { |path, message| puts "::error file=#{path}::#{message}" }
exit(failures.empty? ? 0 : 1)
