/// The durable states of a background task, as the Agent spells them.
///
/// The Agent's stored tokens are the enum names (`timedOut`) or the two-word
/// storage name (`awaiting_user`), and older producers may send the snake-case
/// form (`timed_out`), so tokens are compared with separators removed.
enum BackgroundTaskState { running, awaitingUser, done, error, timedOut, cancelled, interrupted, unknown }

BackgroundTaskState backgroundTaskStateFromToken(String? token) =>
    switch ((token ?? '').replaceAll('_', '').toLowerCase()) {
      'running' => BackgroundTaskState.running,
      'awaitinguser' => BackgroundTaskState.awaitingUser,
      'done' || 'delivered' || 'finished' || 'completed' => BackgroundTaskState.done,
      'error' || 'failed' => BackgroundTaskState.error,
      'timedout' || 'timeout' => BackgroundTaskState.timedOut,
      'cancelled' || 'canceled' => BackgroundTaskState.cancelled,
      'interrupted' => BackgroundTaskState.interrupted,
      _ => BackgroundTaskState.unknown,
    };
