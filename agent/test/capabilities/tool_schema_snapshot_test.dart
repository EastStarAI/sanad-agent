// Plan 138 (138-03) — model-visible tool schema snapshot.
//
// Tool names, JSON schemas, and the order they transmit in are what the model
// sees, so a move-only split of the per-turn catalog must not reword or reorder
// any of them. Each literal below is the exact payload the runtime produced when
// 138-03 landed; it is a characterization snapshot, not a specification. Change
// it only when a change is meant to alter the model-visible contract — Task 546h
// made the payload order name-sorted with the bridges last, which is why the
// lists below are no longer registration order — never to make a move pass.

import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// Keeps the snapshot hermetic: the real manager reads the Sanad Home settings
/// document, which a Dart test must never open.
class _NoMcpRuntimeManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

const Map<String, Object> _platformTool = {
  'name': 'client_screenshot',
  'display_name': 'Client Screenshot',
  'description': 'Capture the client window.',
  'input_schema': {
    'type': 'object',
    'properties': {
      'target': {'type': 'string'},
    },
  },
  'platform_id': 'client-1',
  'category': 'platform_capture',
  'approval': {'mode': 'ask', 'sensitive': true},
};

// Plan 252, appendix: texts the model reads.
const _backgroundSuffix =
    'A long command moves to the background by itself. Never add &, nohup '
    'or sleep, and never check repeatedly whether it has finished.';
const _defaultRangeSentence =
    'When omitted, the default is 60000 (one minute); allowed range '
    '1000..600000.';
const _commandBackgroundProperties = {
  'background': {
    'type': 'boolean',
    'description':
        'Start in the background now and return at once: for a server, a '
        'watcher, or work whose result you do not need now. Its result arrives '
        'here by itself when it ends.',
  },
  'background_after_ms': {
    'type': 'integer',
    'description':
        'How long this reply waits for the command, in milliseconds. If it is '
        'still running after that, it continues in the background and its '
        'result arrives here when it ends. Use a higher value only when you can '
        'do nothing useful without the result. $_defaultRangeSentence',
  },
  'timeout_ms': {
    'type': 'integer',
    'description':
        'Optional. Stop the command after this many milliseconds in total, in '
        'the background too. Leave it out unless the command must be stopped; a '
        'command without it runs until it ends or is stopped.',
  },
};
const _questionBackgroundProperties = {
  'background': {
    'type': 'boolean',
    'description':
        'Show the question card and go on working now; the answer arrives here '
        'by itself.',
  },
  'background_after_ms': {
    'type': 'integer',
    'description':
        'How long this reply waits for the user\'s answer before it continues '
        'in the background, in milliseconds. If the user has not answered '
        'after that, the question waits in the background and the answer '
        'arrives here by itself. Use a higher value only when you can do '
        'nothing useful without the answer. $_defaultRangeSentence',
  },
  'timeout_ms': {
    'type': 'integer',
    'description':
        'Optional. Withdraw the question after this many milliseconds in '
        'total, in the background too. Leave it out unless the question must '
        'be withdrawn; a question without it waits until it is answered or '
        'cancelled.',
  },
};
const _secretFormBackgroundProperties = {
  'background': {
    'type': 'boolean',
    'description':
        'Show the secret form and go on working now; the result arrives here '
        'by itself.',
  },
  'background_after_ms': {
    'type': 'integer',
    'description':
        'How long this reply waits for the user\'s answer before it continues '
        'in the background, in milliseconds. If the user has not submitted '
        'the form after that, it waits in the background and the result '
        'arrives here by itself. Use a higher value only when you can do '
        'nothing useful without it. $_defaultRangeSentence',
  },
  'timeout_ms': {
    'type': 'integer',
    'description':
        'Optional. Withdraw the secret form after this many milliseconds in '
        'total, in the background too. Leave it out unless the form must be '
        'withdrawn; a form without it waits until it is answered or cancelled.',
  },
};

/// Model-visible schemas for a workspace turn, keyed by the names the payload
/// transmits.
const Map<String, Map<String, Object?>> _workspaceTurnSchemas = {
  'background_task': {
    'description':
        'Follow or stop a call that is running in the background of this conversation. `list` shows every live task and the most recent finished ones, `output` reads the latest output of one task, and `stop` stops one task. A finished result arrives in the conversation by itself; there is no wait action.',
    'parameters': {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['list', 'output', 'stop'],
          'description': 'What to do with the background work.',
        },
        'task_id': {
          'type': 'string',
          'description':
              'The task id from the first entry; required for output and stop.',
        },
      },
      'required': ['action'],
      'additionalProperties': false,
    },
  },
  'web_search': {
    'description':
        'Search the web from the local runtime with optional domain filtering and result limits.',
    'parameters': {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'allowed_domains': {
          'type': 'array',
          'items': {'type': 'string'},
          'description':
              'Optional list of domains to restrict search results to (e.g. ["wikipedia.org"]).',
        },
        'limit': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 10,
          'description':
              'Optional limit on the number of search hits returned.',
        },
      },
      'required': ['query'],
      'additionalProperties': false,
    },
  },
  'web_fetch': {
    'description':
        'Fetch the content of specific URLs concurrently and summarize them.',
    'parameters': {
      'type': 'object',
      'properties': {
        'urls': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': 'List of URLs to fetch content from (max 5 URLs).',
        },
        'prompt': {'type': 'string'},
      },
      'required': ['urls'],
      'additionalProperties': false,
    },
  },
  'skill_load': {
    'description':
        'Load a local skill definition from workspace or user skill directories.',
    'parameters': {
      'type': 'object',
      'properties': {
        'skill': {'type': 'string'},
      },
      'required': ['skill'],
      'additionalProperties': false,
    },
  },
  'system_ask_user': {
    'description':
        'Ask the user one or more clarifying questions (up to 5) to resolve design ambiguity, missing details, or decision-making. Each question must have exactly 3 options. If the user answers while the question is in the foreground, you receive the answer in this turn.',
    'parameters': {
      'type': 'object',
      'properties': {
        ..._questionBackgroundProperties,
        'questions': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 5,
          'items': {
            'type': 'object',
            'properties': {
              'question': {
                'type': 'string',
                'description': 'The clarifying question text.',
              },
              'options': {
                'type': 'array',
                'minItems': 3,
                'maxItems': 3,
                'items': {'type': 'string'},
                'description':
                    'Exactly 3 predefined options for the user to choose from.',
              },
            },
            'required': ['question', 'options'],
            'additionalProperties': false,
          },
        },
      },
      'required': ['questions'],
      'additionalProperties': false,
    },
  },
  'shell_execute': {
    'description':
        'Execute a shell command. Starts inside the active workspace; do not "cd" to it. '
        '$_backgroundSuffix',
    'parameters': {
      'type': 'object',
      'properties': {
        ..._commandBackgroundProperties,
        'command': {'type': 'string'},
        'cwd': {
          'type': 'string',
          'description':
              'Optional subdirectory relative to workspace root. Do not use for root.',
        },
        'description': {
          'type': 'string',
          'description':
              'A concise sentence of no more than seven words that explains to the user, in their own language, the purpose or goal of executing this command.',
        },
        'secrets': {
          'type': 'array',
          'items': {'type': 'string'},
          'maxItems': 16,
          'description':
              'Names of stored user secrets to expose to this command as environment variables. Only these are injected; values never appear in the result.',
        },
      },
      'required': ['command', 'description'],
      'additionalProperties': false,
    },
  },
  'file_read': {
    'description':
        'Read a file or list a directory. Paths inside the workspace execute directly; external paths require full access or user approval. Files return up to 2000 lines, with offset for later sections, and directories return paginated entries.',
    'parameters': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'offset': {'type': 'integer', 'minimum': 0},
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 2000},
      },
      'required': ['path'],
      'additionalProperties': false,
    },
  },
  'file_write': {
    'description':
        'Create or replace a text file inside the workspace or at an authorized external path.',
    'parameters': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'content': {'type': 'string'},
      },
      'required': ['path', 'content'],
      'additionalProperties': false,
    },
  },
  'file_edit': {
    'description':
        'Perform exact string replacements inside the workspace or in an authorized external file. Provide either old_string and new_string for a single replacement, or edits for multiple non-contiguous replacements in the same file. Each old_string must preserve indentation and must not include file_read line-number prefixes. Fails atomically if any match is missing or ambiguous unless replace_all is true, or if edits overlap.',
    'parameters': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'old_string': {'type': 'string'},
        'new_string': {'type': 'string'},
        'replace_all': {'type': 'boolean'},
        'edits': {
          'type': 'array',
          'description':
              'Optional list of edits to apply in one call. Each edit requires old_string and new_string.',
          'items': {
            'type': 'object',
            'properties': {
              'old_string': {'type': 'string'},
              'new_string': {'type': 'string'},
              'replace_all': {'type': 'boolean'},
            },
            'required': ['old_string', 'new_string'],
            'additionalProperties': false,
          },
        },
      },
      'required': ['path'],
      'additionalProperties': false,
    },
  },
  'search_glob': {
    'description':
        'Match file patterns in the workspace or an authorized external directory. Supports patterns like "**/*.dart" and returns matches sorted by modification time.',
    'parameters': {
      'type': 'object',
      'properties': {
        'pattern': {'type': 'string'},
        'path': {'type': 'string'},
      },
      'required': ['pattern'],
      'additionalProperties': false,
    },
  },
  'search_grep': {
    'description':
        'Search file contents in the workspace or an authorized external path using regular expressions, with optional glob filtering and line-numbered matches.',
    'parameters': {
      'type': 'object',
      'properties': {
        'pattern': {'type': 'string'},
        'path': {'type': 'string'},
        'glob': {'type': 'string'},
        'line_numbers': {'type': 'boolean'},
        'case_insensitive': {'type': 'boolean'},
        'head_limit': {'type': 'integer', 'minimum': 1, 'maximum': 100},
        'offset': {'type': 'integer', 'minimum': 0},
        'before': {'type': 'integer', 'minimum': 0, 'maximum': 20},
        'after': {'type': 'integer', 'minimum': 0, 'maximum': 20},
        'context': {'type': 'integer', 'minimum': 0, 'maximum': 20},
      },
      'required': ['pattern'],
      'additionalProperties': false,
    },
  },
  'show_image': {
    'description':
        'Show one picture file to the user in the conversation, when the user asks to see it or must choose between pictures. To look at a picture yourself, use view_image.',
    'parameters': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
      },
      'required': ['path'],
      'additionalProperties': false,
    },
  },
  'view_image': {
    'description':
        'Inspect one local PNG, JPEG, or WebP image from the current workspace or admitted session attachments.',
    'parameters': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'detail': {
          'type': 'string',
          'enum': ['low', 'auto', 'high', 'original'],
          'default': 'auto',
        },
      },
      'required': ['path'],
      'additionalProperties': false,
    },
  },
};

/// Schemas a turn adds beyond the workspace set: the owner-only secret
/// tool and the platform tool mapping.
const Map<String, Map<String, Object?>> _ownerTurnAdditions = {
  'system_secrets': {
    'description':
        'Manage user secrets in the vault. list returns names. request asks the user to type secrets in a secure form; use it instead of writing it into a command when the user has the value or typed it in the conversation. delete removes approved names. save uses name and value_file: write the value alone into a temporary file with a command that does not print it (from the clipboard or another file, move it there the same way); the tool deletes that file. Never print a value. Background: request only.',
    'parameters': {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['list', 'request', 'save', 'delete'],
        },
        'reason': {'type': 'string', 'description': 'request: why needed.'},
        'fields': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 10,
          'items': {
            'type': 'object',
            'properties': {
              'name': {
                'type': 'string',
                'description': 'Environment variable name.',
              },
              'label': {'type': 'string', 'description': 'Shown in the form.'},
              'description': {
                'type': 'string',
                'description': 'Where to find it.',
              },
              'masked': {
                'type': 'boolean',
                'description': 'Hide input (default true).',
              },
              'required': {
                'type': 'boolean',
                'description': 'Required (default true).',
              },
            },
            'required': ['name', 'label'],
            'additionalProperties': false,
          },
        },
        'name': {'type': 'string'},
        'value_file': {'type': 'string'},
        'names': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 16,
          'items': {'type': 'string'},
        },
        ..._secretFormBackgroundProperties,
      },
      'required': ['action'],
      'additionalProperties': false,
    },
  },
  'client_screenshot': {
    'description': 'Capture the client window.',
    'parameters': {
      'type': 'object',
      'properties': {
        'target': {'type': 'string'},
      },
    },
  },
};

/// Schemas of the deferred-tool discovery bridges, which every turn carries
/// because they are how a withheld connector or plugin tool is reached.
const Map<String, Map<String, Object?>> _bridgeSchemas = {
  'tool_search': {
    'description':
        'Search the deferred connector and plugin tools that are not in your tool payload. Returns matching names with their owner and purpose; call tool_describe for a JSON schema and tool_call to execute one.',
    'parameters': {
      'type': 'object',
      'properties': {
        'query': {
          'type': 'string',
          'minLength': 2,
          'description':
              'Keywords, or a full tool name, describing the capability you need.',
        },
        'limit': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 25,
          'description': 'Optional maximum number of results.',
        },
      },
      'required': ['query'],
      'additionalProperties': false,
    },
  },
  'tool_describe': {
    'description':
        'Return the JSON schema and purpose of one tool by exact name, including a deferred tool that is not in your tool payload. Call tool_call with the returned schema-shaped arguments to execute it.',
    'parameters': {
      'type': 'object',
      'properties': {
        'name': {
          'type': 'string',
          'description': 'Exact registered tool name.',
        },
      },
      'required': ['name'],
      'additionalProperties': false,
    },
  },
  'tool_call': {
    'description':
        'Execute one deferred connector or plugin tool that is not in your tool payload. Pass the exact tool name and an arguments object that matches the schema returned by tool_describe. The call passes the same permission, approval, and validation path as a direct call.',
    'parameters': {
      'type': 'object',
      'properties': {
        'name': {
          'type': 'string',
          'description': 'Exact registered tool name.',
        },
        'arguments': {
          'type': 'object',
          'additionalProperties': true,
          'description':
              'Arguments object for the target tool, shaped by its JSON schema.',
        },
      },
      'required': ['name'],
      'additionalProperties': false,
    },
  },
};

void main() {
  useIsolatedSanadTestHome();

  late Directory sanadHome;
  late LocalRuntimeCatalog catalog;

  setUp(() async {
    sanadHome = await Directory.systemTemp.createTemp('tool_schema_snapshot');
    catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: sanadHome.path,
        currentWorkingDirectory: sanadHome.path,
      ),
      mcpRuntimeManager: _NoMcpRuntimeManager(),
    );
  });

  tearDown(() async {
    await sanadHome.delete(recursive: true);
  });

  test('a workspace turn exposes exactly these model-visible tools', () async {
    final registry = ToolsRegistry();
    registry.registerTools(
      await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'thread-schema',
          message: 'schema snapshot',
          workspaceId: sanadHome.path,
        ),
      ),
    );

    expect(
      registry.payloadSchemas.map((schema) => schema.name).toList(),
      <String>[
        'background_task',
        'file_edit',
        'file_read',
        'file_write',
        'search_glob',
        'search_grep',
        'shell_execute',
        'show_image',
        'skill_load',
        'system_ask_user',
        'view_image',
        'web_fetch',
        'web_search',
        'tool_call',
        'tool_describe',
        'tool_search',
      ],
    );
    _expectSchemas(registry.payloadSchemas, {
      ..._workspaceTurnSchemas,
      ..._bridgeSchemas,
    });
  });

  test(
    'an owner turn without a workspace adds only the owner and platform tools',
    () async {
      final registry = ToolsRegistry();
      registry.registerTools(
        await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'thread-schema',
            message: 'schema snapshot',
            metadata: CommandAuthority.stampTurnMetadata({
              'platform_tools': [_platformTool],
            }, CommandAuthority.owner),
          ),
        ),
      );

      expect(
        registry.payloadSchemas.map((schema) => schema.name).toList(),
        <String>[
          'background_task',
          'client_screenshot',
          'skill_load',
          'system_ask_user',
          'system_secrets',
          'web_fetch',
          'web_search',
          'tool_call',
          'tool_describe',
          'tool_search',
        ],
      );
      _expectSchemas(registry.payloadSchemas, {
        'background_task': _workspaceTurnSchemas['background_task']!,
        'system_ask_user': _workspaceTurnSchemas['system_ask_user']!,
        ..._ownerTurnAdditions,
        ..._bridgeSchemas,
      });
    },
  );

  test('an attachment-only turn offers view_image, show_image and admitted read tools', () async {
    final attachmentCatalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: sanadHome.path,
        currentWorkingDirectory: sanadHome.path,
      ),
      mcpRuntimeManager: _NoMcpRuntimeManager(),
      admittedAttachmentPathsResolver: (sessionId) async => [
        '${sanadHome.path}/attachments/shot.png',
      ],
    );

    final registry = ToolsRegistry();
    registry.registerTools(
      await attachmentCatalog.buildTools(
        registry: registry,
        request: const AgentTurnRequest(
          sessionId: 'thread-schema',
          message: 'schema snapshot',
        ),
      ),
    );

    expect(
      registry.payloadSchemas.map((schema) => schema.name).toList(),
      <String>[
        'background_task',
        'file_read',
        'search_glob',
        'search_grep',
        'show_image',
        'skill_load',
        'system_ask_user',
        'view_image',
        'web_fetch',
        'web_search',
        'tool_call',
        'tool_describe',
        'tool_search',
      ],
    );
    _expectSchemas(registry.payloadSchemas, {
      'background_task': _workspaceTurnSchemas['background_task']!,
      'file_read': {
        'description':
            'Read one admitted session attachment file (path or file:// link).',
        'parameters': _workspaceTurnSchemas['file_read']!['parameters'],
      },
      'search_glob': {
        'description':
            'Match one admitted session attachment file (path or file:// link).',
        'parameters': {
          ..._workspaceTurnSchemas['search_glob']!['parameters']!
              as Map<String, Object?>,
          'required': ['pattern', 'path'],
        },
      },
      'search_grep': {
        'description':
            'Search one admitted session attachment file (path or file:// link).',
        'parameters': {
          ..._workspaceTurnSchemas['search_grep']!['parameters']!
              as Map<String, Object?>,
          'required': ['pattern', 'path'],
        },
      },
      'show_image': _workspaceTurnSchemas['show_image']!,
      'skill_load': _workspaceTurnSchemas['skill_load']!,
      'system_ask_user': _workspaceTurnSchemas['system_ask_user']!,
      'view_image': _workspaceTurnSchemas['view_image']!,
      'web_fetch': _workspaceTurnSchemas['web_fetch']!,
      'web_search': _workspaceTurnSchemas['web_search']!,
      ..._bridgeSchemas,
    });
  });
}

/// Asserts every expected tool kept its exact model-visible schema.
void _expectSchemas(
  List<ToolSchema> schemas,
  Map<String, Map<String, Object?>> expected,
) {
  final actual = <String, Map<String, Object?>>{
    for (final schema in schemas)
      if (expected.containsKey(schema.name))
        schema.name: {
          'description': schema.description,
          'parameters': schema.parameters,
        },
  };

  expect(
    actual,
    expected,
    reason:
        'The model-visible tool schemas changed. A move-only split must not '
        'reword a name, description, or JSON schema.',
  );
}
