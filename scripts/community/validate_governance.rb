#!/usr/bin/env ruby
# frozen_string_literal: true

require 'json'
require 'yaml'
require 'set'

ROOT = File.expand_path('../..', __dir__)
REQUIRED_GROUPS = {
  'type' => %w[type/bug type/feature type/docs type/security type/performance type/refactor type/test type/maintenance],
  'component' => %w[comp/agent comp/client comp/protocol comp/providers comp/tools comp/install-update comp/ci-release comp/docs],
  'platform' => %w[platform/windows platform/macos platform/linux platform/android platform/ios platform/web],
  'priority' => %w[P0-critical P1-high P2-medium P3-low],
  'triage' => %w[needs-triage needs-repro needs-decision blocked ready-for-contributor good-first-issue help-wanted],
  'closure' => %w[duplicate invalid wontfix not-planned],
  'protected-review' => %w[maintainer-reviewed security-reviewed release-reviewed],
  'size' => %w[size/small size/medium size/large]
}.freeze

SKILL_TEMPLATE = '.agents/skills/sanad-orchestrator/references/checklist-template.md'
SKILL_TEMPLATE_FIXTURE = 'scripts/community/fixtures/checklist-template-personal-data.md'
PERSONAL_DATA_PATTERNS = {
  'absolute user path' => %r{(?:\A|[^A-Za-z0-9])/(?:Users|home)/|[A-Za-z]:[\\/]+(?i:Users)[\\/]},
  'email address' => /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/,
  'UUID' => /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/i,
  'IPv4 address' => /\b(?:\d{1,3}\.){3}\d{1,3}\b/,
  'dynamic host' => /\b[a-z0-9-]+\.duckdns\.org\b/i
}.freeze


def fail_validation(message)
  warn "Governance validation failed: #{message}"
  exit 1
end


def load_yaml(path)
  YAML.safe_load(File.read(path), aliases: false) || {}
rescue Psych::SyntaxError => e
  fail_validation("invalid YAML in #{path.sub(ROOT + '/', '')}: #{e.message.lines.first.strip}")
end

def personal_data_violations(text)
  violations = []
  text.each_line.with_index(1) do |line, number|
    PERSONAL_DATA_PATTERNS.each do |name, pattern|
      violations << "#{name} at line #{number}" if line.match?(pattern)
    end
  end
  violations
end

labels_path = if ARGV.first == '--labels-only'
                ARGV[1] || File.join(ROOT, '.github/labels.yml')
              else
                File.join(ROOT, '.github/labels.yml')
              end
labels_data = load_yaml(labels_path)
labels = labels_data['labels']
fail_validation('labels manifest must contain a non-empty labels list') unless labels.is_a?(Array) && !labels.empty?

names = Set.new
groups = Hash.new { |hash, key| hash[key] = [] }
labels.each do |label|
  fail_validation('every label must be a mapping') unless label.is_a?(Hash)
  name = label['name'].to_s
  color = label['color'].to_s
  description = label['description'].to_s.strip
  group = label['group'].to_s
  fail_validation("duplicate label #{name}") unless names.add?(name)
  fail_validation("invalid color for #{name}") unless color.match?(/\A[0-9a-fA-F]{6}\z/)
  fail_validation("empty description for #{name}") if description.empty?
  fail_validation("tab or newline in description for #{name}") if description.match?(/[\t\r\n]/)
  fail_validation("unknown group #{group} for #{name}") unless REQUIRED_GROUPS.key?(group)
  groups[group] << name
end
REQUIRED_GROUPS.each do |group, expected|
  actual = groups[group]
  missing = expected - actual
  extra = actual - expected
  fail_validation("group #{group} missing=#{missing.inspect} extra=#{extra.inspect}") unless missing.empty? && extra.empty?
end

if ARGV.first == '--labels-only'
  puts "Labels valid: #{labels.length} unique entries across #{groups.length} groups."
  exit 0
end

yaml_paths = Dir.glob(File.join(ROOT, '.github/**/*.{yml,yaml}')).sort
yaml_paths.each { |path| load_yaml(path) }

issue_forms = Dir.glob(File.join(ROOT, '.github/ISSUE_TEMPLATE/*.yml'))
issue_forms.each do |path|
  data = load_yaml(path)
  next if File.basename(path) == 'config.yml'
  Array(data['labels']).each do |label|
    fail_validation("#{path.sub(ROOT + '/', '')} uses unknown label #{label}") unless names.include?(label)
  end
  serialized = File.read(path).downcase
  fail_validation("#{path.sub(ROOT + '/', '')} does not warn about redaction or secrets") unless serialized.include?('secret') || serialized.include?('redact')
end

config = load_yaml(File.join(ROOT, '.github/ISSUE_TEMPLATE/config.yml'))
fail_validation('blank issues must be disabled') unless config['blank_issues_enabled'] == false

required_files = %w[
  SECURITY.md CONTRIBUTING.md
  .github/CODE_OF_CONDUCT.md .github/GOVERNANCE.md .github/SUPPORT.md
  .github/CODEOWNERS .github/PULL_REQUEST_TEMPLATE.md .github/branch-protection.yml
  .github/discussion-categories.yml docs/operations/code_signing_policy.md
]
required_files.each do |relative|
  path = File.join(ROOT, relative)
  fail_validation("missing #{relative}") unless File.file?(path) && !File.zero?(path)
end

public_text = required_files.map do |relative|
  path = File.join(ROOT, relative)
  File.extname(path).empty? || File.extname(path) == '.md' ? File.read(path) : nil
end.compact.join("\n")
invalid_placeholder_host = ['example', 'invalid'].join('.')
fail_validation('public governance still contains a fake placeholder destination') if public_text.include?(invalid_placeholder_host)

skills = %w[sanad-contribution-triage sanad-pull-request-review sanad-pull-request-lifecycle]
skills.each do |skill|
  path = File.join(ROOT, '.agents/skills', skill, 'SKILL.md')
  fail_validation("missing skill #{skill}") unless File.file?(path)
  text = File.read(path)
  fail_validation("invalid frontmatter for #{skill}") unless text.match?(/\A---\nname: .+\ndescription: .+\n---\n/)
  fail_validation("#{skill} lacks an explicit no-unauthorized-mutation boundary") unless text.downcase.include?('explicit authorization')
end

repository_maintainer_path = File.join(ROOT, '.agents/skills/sanad-repository-maintainer/SKILL.md')
fail_validation('missing sanad-repository-maintainer skill') unless File.file?(repository_maintainer_path)
repository_maintainer = File.read(repository_maintainer_path)
fail_validation('invalid frontmatter for sanad-repository-maintainer') unless repository_maintainer.match?(/\A---\nname: .+\ndescription: .+\n---\n/)
%w[EastStarAI/sanad-agent explicit\ authorization All\ required\ checks\ pass release\ publication production\ deployment].each do |boundary|
  fail_validation("sanad-repository-maintainer is missing boundary #{boundary}") unless repository_maintainer.include?(boundary)
end
%w[AhmedAttia3 viewerPermission SANAD-11 SANAD-12 SANAD-13].each do |private_detail|
  fail_validation("sanad-repository-maintainer exposes non-public operational detail #{private_detail}") if repository_maintainer.include?(private_detail)
end

active_skills = Dir.glob(File.join(ROOT, '.agents/skills/**/SKILL.md')).map { |path| File.read(path) }.join("\n")
fail_validation('ClickUp remains in active public skills') if active_skills.match?(/clickup/i)

template_path = File.join(ROOT, SKILL_TEMPLATE)
fail_validation("missing #{SKILL_TEMPLATE}") unless File.file?(template_path)
template_violations = personal_data_violations(File.read(template_path))
fail_validation("#{SKILL_TEMPLATE} exposes personal data: #{template_violations.join('; ')}") unless template_violations.empty?

# The scan is itself tested: the fixture carries one fake value per pattern, so a
# broken expression cannot silently pass the real template.
fixture_path = File.join(ROOT, SKILL_TEMPLATE_FIXTURE)
fail_validation("missing #{SKILL_TEMPLATE_FIXTURE}") unless File.file?(fixture_path)
fixture_violations = personal_data_violations(File.read(fixture_path))
PERSONAL_DATA_PATTERNS.each_key do |name|
  next if fixture_violations.any? { |violation| violation.start_with?("#{name} at line ") }
  fail_validation("personal-data fixture does not exercise #{name}")
end

# The uppercase fixture line alone cannot prove case handling: assert the
# lowercase Windows drive form and the directory boundary directly.
windows_home = PERSONAL_DATA_PATTERNS['absolute user path']
fail_validation('personal-data scan must reject a lowercase Windows home path') unless 'c:\\Users\\example\\project'.match?(windows_home)
fail_validation('personal-data scan must require a directory boundary after Users') if 'c:\\Usersettings\\example'.match?(windows_home)

roles_manifest_path = File.join(ROOT, 'agent/skill_roles.json')
fail_validation('missing repository skill roles manifest agent/skill_roles.json') unless File.file?(roles_manifest_path)
roles_manifest = begin
  JSON.parse(File.read(roles_manifest_path))
rescue JSON::ParserError => e
  fail_validation("invalid JSON in agent/skill_roles.json: #{e.message.lines.first.strip}")
end
fail_validation('skill roles manifest schema_version must be 1') unless roles_manifest.is_a?(Hash) && roles_manifest['schema_version'] == 1
role_rows = roles_manifest['skills']
fail_validation('skill roles manifest must contain a non-empty skills list') unless role_rows.is_a?(Array) && !role_rows.empty?
approved_roles = ['study', 'critic', 'writer', 'reviewer', 'tester', 'planner', 'coordinator', 'merge', 'browser', 'issue writer', 'user-facing', 'operator/user']
skill_dirs = Dir.glob(File.join(ROOT, '.agents/skills/*')).select { |path| File.directory?(path) }.map { |path| File.basename(path) }.sort
recorded_ids = []
role_rows.each do |row|
  fail_validation('each skill roles entry must be an object') unless row.is_a?(Hash)
  id = row['id']
  fail_validation("skill roles entry has invalid id: #{id.inspect}") unless id.is_a?(String) && id.match?(/\A[a-z0-9]+(?:-[a-z0-9]+)*\z/)
  fail_validation("skill roles entry #{id} is duplicated") if recorded_ids.include?(id)
  recorded_ids << id
  fail_validation("skill roles entry #{id} has wrong source") unless row['source'] == ".agents/skills/#{id}"
  roles = row['roles']
  fail_validation("skill roles entry #{id} must list at least one role") unless roles.is_a?(Array) && !roles.empty?
  fail_validation("skill roles entry #{id} has duplicate roles") unless roles.uniq.length == roles.length
  roles.each do |role|
    fail_validation("skill roles entry #{id} names unapproved role #{role.inspect}") unless approved_roles.include?(role)
  end
end
fail_validation("skill roles manifest does not match .agents/skills folders: #{(skill_dirs - recorded_ids).join(', ')}") unless (skill_dirs - recorded_ids).empty?
fail_validation("skill roles manifest records missing folders: #{(recorded_ids - skill_dirs).join(', ')}") unless (recorded_ids - skill_dirs).empty?

bundled_path = File.join(ROOT, 'agent/bundled_skills.json')
if File.file?(bundled_path)
  bundled_manifest = JSON.parse(File.read(bundled_path))
  fail_validation('bundled_skills.json must remain product-only without roles') if (bundled_manifest['skills'] || []).any? { |row| row.key?('roles') }
end

setup_fvm = File.read(File.join(ROOT, '.github/actions/setup-fvm/action.yml'))
fail_validation('FVM setup must invoke the explicit main entrypoint') unless setup_fvm.include?('dart pub global run fvm:main install')
fail_validation('FVM setup must not execute a platform-specific PUB_CACHE path') if setup_fvm.include?('"$PUB_CACHE/bin/fvm" install')
fail_validation('FVM setup uses the removed implicit package entrypoint') if setup_fvm.include?('dart pub global run fvm install')

workflow = File.read(File.join(ROOT, '.github/workflows/ci.yml'))
%w[classify history sensitive-review all-required].each do |job|
  fail_validation("CI is missing #{job} job") unless workflow.match?(/^  #{Regexp.escape(job)}:/)
end
fail_validation('aggregate check name is unstable') unless workflow.include?('name: All required checks pass')
fail_validation('Public CI must not restart on label events') if workflow.include?('labeled')
fail_validation('protected-label job must read current labels at run time') unless workflow.include?('pulls/$PR_NUMBER') && !workflow.include?('github.event.pull_request.labels')
protected_labels_workflow = File.read(File.join(ROOT, '.github/workflows/protected-labels.yml'))
fail_validation('protected-label re-verification must be dispatched on demand') unless protected_labels_workflow.include?('workflow_dispatch:') && protected_labels_workflow.include?('pr_number:') && protected_labels_workflow.include?('required: true')
fail_validation('protected-label re-verification must not run on label events') if protected_labels_workflow.include?('labeled') || protected_labels_workflow.include?('pull_request:')
fail_validation('protected-label dispatch must validate an open pull request') unless protected_labels_workflow.include?('pulls/$PR_NUMBER') && protected_labels_workflow.include?('.state')
fail_validation('protected-label dispatch must re-run the protected review job') unless protected_labels_workflow.include?('REVIEW_JOB: Verify protected review labels') && protected_labels_workflow.include?('/rerun"')
fail_validation('only Public CI may emit the required aggregate check') if protected_labels_workflow.match?(/^\s*name: All required checks pass/)
%w[maintainer-reviewed security-reviewed release-reviewed].each do |label|
  fail_validation("protected label #{label} is not verified by Public CI") unless workflow.include?(label)
end
fail_validation('protected-label dispatch must not gate on label names') if protected_labels_workflow.match?(/maintainer-reviewed|security-reviewed|release-reviewed/)
fail_validation('fork PRs must not use pull_request_target') if workflow.include?('pull_request_target')
fail_validation('CI must not require the organization-licensed Gitleaks Action') if workflow.include?('gitleaks/gitleaks-action') || workflow.include?('GITLEAKS_LICENSE')
fail_validation('Gitleaks archive must be checksum verified before execution') unless workflow.include?('sha256sum --check')
fail_validation('Gitleaks scan must use the reviewed config, redact findings, and scan the checked-out source') unless workflow.include?('gitleaks" detect --source . --config .gitleaks.toml --redact --no-banner')

gitleaks_config = File.read(File.join(ROOT, '.gitleaks.toml'))
fail_validation('Gitleaks config must extend the default rules') unless gitleaks_config.include?('useDefault = true')
fail_validation('Gitleaks fixture allowlist must be limited to generic API-key findings') unless gitleaks_config.include?('rules = ["generic-api-key"]')
%w[
  agent/test/core/provider_runtime/provider_instance_service_test\\.dart
  agent/test/core/secrets_redactor_test\\.dart
  agent/test/interfaces/interfaces_test\\.dart
].each do |fixture|
  fail_validation("Gitleaks config is missing reviewed fixture #{fixture}") unless gitleaks_config.include?(fixture)
end

discord_path = File.join(ROOT, '.github/workflows/discord-notifications.yml')
discord_workflow = File.read(discord_path)
discord_steps = load_yaml(discord_path).dig('jobs', 'notify', 'steps')
build_notification = discord_steps&.find { |step| step['id'] == 'message' }
send_notification = discord_steps&.find { |step| step['name'] == 'Send approved notification' }
fail_validation('Discord workflow must keep build and send steps separate') unless build_notification && send_notification
fail_validation('Discord webhook secret must not be exposed to the payload build step') if build_notification.fetch('env', {}).key?('DISCORD_WEBHOOK_URL')
fail_validation('Discord webhook secret must be scoped to the final send step') unless send_notification.fetch('env', {})['DISCORD_WEBHOOK_URL'].to_s.include?('secrets.DISCORD_WEBHOOK_URL')
fail_validation('Discord notifications must use the repository webhook secret') unless discord_workflow.include?('secrets.DISCORD_WEBHOOK_URL')
fail_validation('Discord notifications must resolve merged pull requests from protected main pushes') unless discord_workflow.include?('commits/${GITHUB_SHA}/pulls') && discord_workflow.include?('.merged_at != null') && discord_workflow.include?('.base.ref == "main"')
fail_validation('Discord notifications must hydrate complete pull-request actor data') unless discord_workflow.include?('pulls/${number}') && discord_workflow.include?('.merged_by.login')
# A Release published with the repository token emits no `release: published`
# event that could start another workflow, so a published Release is announced
# from the completing release workflow run instead.
fail_validation('Discord notifications must follow the completing release workflow run') unless discord_workflow.include?('workflow_run:') && discord_workflow.include?('workflows: ["Prepare stable release"]') && discord_workflow.include?('types: [completed]')
fail_validation('Discord notifications must not rely on the token-suppressed release event') if discord_workflow.match?(/^  release:/)
fail_validation('Discord notifications must ignore an unfinished or failed release run') unless discord_workflow.include?('RUN_CONCLUSION: ${{ github.event.workflow_run.conclusion }}') && discord_workflow.include?('if [[ "$RUN_CONCLUSION" != success ]]')
fail_validation('Discord notifications must resolve only a published Stable Release') unless discord_workflow.include?('.draft == false') && discord_workflow.include?('.prerelease == false') && discord_workflow.include?('(.tag_name | test("^v[0-9]+')
fail_validation('Discord notifications must resolve the Release the completing run published') unless discord_workflow.include?('published_at | fromdateiso8601') && discord_workflow.include?('/commits/${tag}') && discord_workflow.include?('!= "$RUN_SHA"')
fail_validation('Discord notifications must announce only after the Production asset jobs succeeded') unless discord_workflow.include?("PRODUCTION_JOB_PREFIX: 'Deploy Stable Production assets / '") && discord_workflow.include?('for surface in updates web installers') && discord_workflow.include?('the announcement must not precede Production')
fail_validation('Discord notifications must announce each tag once') unless discord_workflow.include?('ANNOUNCEMENT_LEDGER_PREFIX: discord-announcement-') && discord_workflow.include?('actions/artifacts?name=') && discord_workflow.include?('name: discord-announcement-${{ steps.release.outputs.tag }}')
fail_validation('Discord notifications must suppress mentions') unless discord_workflow.include?('allowed_mentions: {parse: []}')
fail_validation('Discord webhook secret must be referenced exactly once') unless discord_workflow.scan('secrets.DISCORD_WEBHOOK_URL').length == 1
%w[pull_request pull_request_target issues workflow_dispatch].each do |event|
  fail_validation("Discord notifications must not subscribe to #{event}") if discord_workflow.match?(/^  #{Regexp.escape(event)}:/)
end

puts "Governance artifacts valid: #{labels.length} labels, #{yaml_paths.length} YAML files, #{skills.length} contribution skills, 1 repository maintainer skill, #{role_rows.length} skill role records."
