#!/usr/bin/env ruby
# frozen_string_literal: true

# Fail when a task file the branch added or moved into docs/plans/tasks/done/
# still has an open gate (`- [ ]`).
#
# Only the branch's own archive entries are checked, compared with the merge
# base with `main`: the done/ archive keeps historical open items as recorded,
# so editing an old done file is not a failure, and moving a file back out of
# the archive is not either.
#
# A checkbox inside a fenced code block is an example, not a gate.
#
# Base ref, in order: the first argument, BASE_SHA (what CI passes from the
# pull-request/merge-group payload), local `main` (the queue candidate and a
# developer checkout), then `origin/main` (a CI checkout has no local main).
#
# Usage: check_done_gates.rb [base-ref]
# Exit:  0 every added or moved done file has closed gates,
#        1 at least one open gate,
#        2 the base ref or the diff could not be read.

DONE_DIR = 'docs/plans/tasks/done'

def git(*arguments)
  output = IO.popen(['git', *arguments], err: %i[child out], &:read)
  [output, $?.exitstatus]
end

def resolve_base
  explicit = ARGV[0] || ENV['BASE_SHA']
  return explicit if explicit && !explicit.empty?

  %w[main origin/main].find do |candidate|
    _, status = git('rev-parse', '--verify', '--quiet', "#{candidate}^{commit}")
    status.zero?
  end
end

base = resolve_base
if base.nil?
  warn 'No base ref: pass one, set BASE_SHA, or provide a main branch.'
  exit 2
end

merge_base, status = git('merge-base', 'HEAD', base)
unless status.zero?
  warn "Could not find the merge base with #{base}: #{merge_base.strip}"
  exit 2
end
merge_base = merge_base.strip

diff, status = git(
  'diff', '--name-status', '--find-renames', '--diff-filter=AR',
  merge_base, 'HEAD', '--', DONE_DIR
)
unless status.zero?
  warn "Could not diff against #{merge_base}: #{diff.strip}"
  exit 2
end

archived = diff.lines.filter_map do |line|
  fields = line.chomp.split("\t")
  next if fields.length < 2

  # A rename names the old path first and the new path last: only where the
  # file now lives decides whether it was archived by this branch, and a
  # rename inside the archive keeps its recorded gates as history.
  path = fields.last
  next unless path.start_with?("#{DONE_DIR}/") && File.file?(path)
  next if fields.length >= 3 && fields[1].start_with?("#{DONE_DIR}/")

  path
end

open_gates = 0
archived.each do |path|
  fence = nil
  File.foreach(path, encoding: 'UTF-8').with_index(1) do |line, number|
    if (marker = /\A\s*(`{3,}|~{3,})/.match(line)&.[](1))
      if fence.nil?
        fence = marker
      elsif marker[0] == fence[0] && marker.length >= fence.length
        fence = nil
      end
      next
    end
    next if fence
    next unless /\A\s*[-*]\s+\[ \]/.match?(line)

    open_gates += 1
    puts "::error file=#{path},line=#{number}::open gate: #{line.strip}"
  end
end
exit(open_gates.zero? ? 0 : 1)
