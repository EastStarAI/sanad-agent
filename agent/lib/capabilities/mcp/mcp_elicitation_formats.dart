/// Format validators for string fields in MCP elicitation forms.
///
/// Shared by the parser/decision validator so a submitted value matches the
/// bounded schema formats the Client renders (email, URI, date, date-time).
abstract final class McpElicitationFormats {
  static bool matchesFormat(String format, String value) {
    switch (format.toLowerCase()) {
      case 'email':
        return _isEmail(value);
      case 'uri':
        return _isUri(value);
      case 'date':
        return _isDate(value);
      case 'date-time':
        return _isDateTime(value);
      default:
        return true;
    }
  }

  static final _dateRe = RegExp(r'^([0-9]{4})-([0-9]{2})-([0-9]{2})$');

  static bool _isDate(String value) {
    final m = _dateRe.firstMatch(value);
    if (m == null) return false;
    final year = int.parse(m[1]!);
    final month = int.parse(m[2]!);
    final day = int.parse(m[3]!);
    if (month < 1 || month > 12 || day < 1) return false;
    final leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    return day <= (month == 2 && leap ? 29 : days[month - 1]);
  }

  static final _dateTimeRe = RegExp(
    r'^([0-9]{4}-[0-9]{2}-[0-9]{2})[Tt]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?'
    r'([Zz]|([+-])([0-9]{2}):([0-9]{2}))$',
  );

  static bool _isDateTime(String value) {
    final m = _dateTimeRe.firstMatch(value);
    if (m == null || !_isDate(m[1]!)) return false;
    final hour = int.parse(m[2]!);
    final minute = int.parse(m[3]!);
    final second = int.parse(m[4]!);
    if (hour > 23 || minute > 59 || second > 60) return false;
    var offset = 0;
    if (m[7] != null) {
      final offHour = int.parse(m[8]!);
      final offMinute = int.parse(m[9]!);
      if (offHour > 23 || offMinute > 59) return false;
      offset = (m[7] == '-' ? -1 : 1) * (offHour * 60 + offMinute);
    }
    if (second == 60) {
      final utcMinute =
          ((hour * 60 + minute - offset) % 1440 + 1440) % 1440;
      if (utcMinute != 23 * 60 + 59) return false;
    }
    return true;
  }

  static final _atext = RegExp(r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+$");
  static final _label = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$');

  static bool _isEmail(String value) {
    String local;
    int at;
    if (value.startsWith('"')) {
      var i = 1;
      for (; i < value.length; i++) {
        final c = value.codeUnitAt(i);
        if (c == 0x5c) {
          if (++i >= value.length) return false;
          final q = value.codeUnitAt(i);
          if (q < 32 || q > 126) return false;
        } else if (c == 0x22) {
          break;
        } else if (c < 32 || c > 126) {
          return false;
        }
      }
      if (i >= value.length) return false;
      at = i + 1;
      if (at >= value.length || value[at] != '@') return false;
      local = value.substring(0, at);
    } else {
      at = value.indexOf('@');
      if (at <= 0) return false;
      local = value.substring(0, at);
      if (!local.split('.').every(_atext.hasMatch)) return false;
    }
    final domain = value.substring(at + 1);
    if (local.isEmpty || domain.isEmpty) return false;
    if (domain.startsWith('[')) {
      if (!domain.endsWith(']')) return false;
      final literal = domain.substring(1, domain.length - 1);
      if (literal.toLowerCase().startsWith('ipv6:')) {
        return _isIPv6(literal.substring(5));
      }
      return _ipv4Re.hasMatch(literal);
    }
    return domain.split('.').every(_label.hasMatch);
  }

  static final _ipv4Re = RegExp(
    r'^(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}$',
  );
  static final _hex16 = RegExp(r'^[0-9A-Fa-f]{1,4}$');

  static bool _isIPv6(String s) {
    if (s.isEmpty) return false;
    var groups = 8;
    var text = s;
    final lastColon = text.lastIndexOf(':');
    if (lastColon >= 0 && text.substring(lastColon + 1).contains('.')) {
      if (!_ipv4Re.hasMatch(text.substring(lastColon + 1))) return false;
      groups = 6;
      text = text.substring(0, lastColon + 1);
      if (text.endsWith(':') && !text.endsWith('::')) {
        text = text.substring(0, text.length - 1);
      }
    }
    final halves = text.split('::');
    if (halves.length > 2) return false;
    List<String> parts(String h) => h.isEmpty ? const [] : h.split(':');
    final head = parts(halves[0]);
    final tail = halves.length == 2 ? parts(halves[1]) : const <String>[];
    if (![...head, ...tail].every(_hex16.hasMatch)) return false;
    final count = head.length + tail.length;
    return halves.length == 2 ? count < groups : count == groups;
  }

  static final _scheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*$');
  static final _uriChars = RegExp(
    r"^[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*$",
  );
  static final _pct = RegExp(r'%(?![0-9A-Fa-f]{2})');
  static final _regName = RegExp(r"^[A-Za-z0-9\-._~!$&'()*+,;=%]*$");

  static bool _isUri(String value) {
    if (!_uriChars.hasMatch(value) || _pct.hasMatch(value)) return false;
    final colon = value.indexOf(':');
    if (colon <= 0 || !_scheme.hasMatch(value.substring(0, colon))) {
      return false;
    }
    var rest = value.substring(colon + 1);
    final hash = rest.indexOf('#');
    final fragment = hash >= 0 ? rest.substring(hash + 1) : '';
    if (hash >= 0) rest = rest.substring(0, hash);
    if (fragment.contains('#') ||
        fragment.contains('[') ||
        fragment.contains(']')) {
      return false;
    }
    if (rest.startsWith('//')) {
      final authorityEnd = rest.indexOf(RegExp(r'[/?]'), 2);
      final authority = authorityEnd < 0
          ? rest.substring(2)
          : rest.substring(2, authorityEnd);
      rest = authorityEnd < 0 ? '' : rest.substring(authorityEnd);
      if (!_isAuthority(authority)) return false;
    }
    return !rest.contains('[') && !rest.contains(']');
  }

  static bool _isAuthority(String authority) {
    var hostPort = authority;
    final at = authority.lastIndexOf('@');
    if (at >= 0) {
      final userinfo = authority.substring(0, at);
      if (userinfo.contains('[') ||
          userinfo.contains(']') ||
          userinfo.contains('@')) {
        return false;
      }
      hostPort = authority.substring(at + 1);
    }
    String host;
    String? port;
    if (hostPort.startsWith('[')) {
      final close = hostPort.indexOf(']');
      if (close < 0) return false;
      host = hostPort.substring(1, close);
      final after = hostPort.substring(close + 1);
      if (after.isNotEmpty) {
        if (!after.startsWith(':')) return false;
        port = after.substring(1);
      }
      final ipvFuture = RegExp(
        r"^[vV][0-9A-Fa-f]+\.[A-Za-z0-9\-._~!$&'()*+,;=:]+$",
      );
      if (!_isIPv6(host) && !ipvFuture.hasMatch(host)) return false;
    } else {
      final c = hostPort.lastIndexOf(':');
      host = c >= 0 ? hostPort.substring(0, c) : hostPort;
      if (c >= 0) port = hostPort.substring(c + 1);
      if (!_regName.hasMatch(host)) return false;
    }
    return port == null || RegExp(r'^[0-9]*$').hasMatch(port);
  }
}
