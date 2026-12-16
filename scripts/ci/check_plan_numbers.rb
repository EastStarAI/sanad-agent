#!/usr/bin/env ruby
# frozen_string_literal: true

# Fail when two active task plans claim the same bare plan number.
#
# Active task plans under docs/plans/tasks are named `<number>-<slug>.md`, so
# two of them with the same leading number share one plan identity. Only the
# top-level active directory is compared: letter-suffixed siblings (`54a-`,
# `460b-`) are distinct plans rather than duplicates of a bare number, and the
# `done/` archive keeps historical numbers as recorded.
#
# Usage: check_plan_numbers.rb [tasks-dir]
# Exit:  0 every active plan number is unique,
#        1 two or more active plans claim the same number,
#        2 the argument is not a directory.

TASKS_DIR = ARGV[0] || 'docs/plans/tasks'

unless File.directory?(TASKS_DIR)
  warn "Not a plans tasks directory: #{TASKS_DIR}"
  exit 2
end

plans_by_number = Hash.new { |plans, number| plans[number] = [] }

Dir.glob(File.join(TASKS_DIR, '*.md')).sort.each do |path|
  match = /\A(\d+)-/.match(File.basename(path))
  next unless match

  plans_by_number[match[1]] << path
end

failures = []
plans_by_number.each do |number, paths|
  next if paths.length < 2

  paths.each do |path|
    others = (paths - [path]).join(', ')
    failures << [path, "duplicate plan number #{number}: also claimed by #{others}"]
  end
end

failures.sort_by!(&:first)
failures.each { |path, message| puts "::error file=#{path}::#{message}" }
exit(failures.empty? ? 0 : 1)
