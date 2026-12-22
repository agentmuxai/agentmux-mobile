import 'package:flutter/material.dart';

import 'feed_theme.dart';
import 'markdown_view.dart';
import 'messages.dart';
import 'transcript.dart';

/// The rows for what isn't the user's own words
/// (`SPEC_FEED_RENDERS_LIKE_THE_DESKTOP_PANE_2026_10_13.md` §7).

TextStyle _small(BuildContext context) => context.feedProse.copyWith(
  fontSize: 12,
  color: context.feed.secondary,
  height: 1.4,
);
TextStyle _mono(BuildContext context) =>
    context.feedCode.copyWith(fontSize: 11.5, color: context.feed.secondary);

/// A line that opens to more: "▸ summary", "▾ summary" and the body under
/// it (the desktop's `CollapsibleMessage`). [bar] draws a 2 px bar on the
/// left.
class CollapsibleLine extends StatelessWidget {
  const CollapsibleLine({
    super.key,
    required this.summary,
    required this.open,
    required this.body,
    this.onToggle,
    this.bar,
  });
  final Widget summary;
  final bool open;
  final Widget Function() body;
  final VoidCallback? onToggle;
  final Color? bar;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: bar == null
          ? null
          : BoxDecoration(border: Border(left: BorderSide(color: bar!, width: 2))),
      padding: EdgeInsets.only(left: bar == null ? 0 : FeedSpace.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 14,
                    height: 18,
                    child: Text(
                      open ? '▾' : '▸',
                      style: TextStyle(fontSize: 10, color: context.feed.secondary),
                    ),
                  ),
                  Expanded(child: summary),
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.only(left: 14, bottom: FeedSpace.s1),
              child: body(),
            ),
        ],
      ),
    );
  }
}

/// A box that scrolls inside past about a sixth of the screen, as the
/// desktop caps an opened jekt or reminder.
Widget _capped(BuildContext context, Widget child) => Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height / 4),
      padding: const EdgeInsets.symmetric(horizontal: FeedSpace.s2, vertical: 6),
      color: context.feed.panel,
      child: SingleChildScrollView(child: child),
    );

String contextSummary(ContextItem item) => switch (item.kind) {
      ContextKind.systemReminder => 'System reminder',
      ContextKind.memory => '🧠 Memory reinjected — ${item.globalCount ?? 0} global, '
          '${item.personalCount ?? 0} personal (~${formatTokens(estimateTokens(item.text))} tok, est.)',
      ContextKind.sessionContext => '⓵ Session context',
      ContextKind.continuation => "🔁 AgentMux's record of the earlier session",
      ContextKind.compactSummary => '📋 Agent given a summary of the conversation',
    };

/// Text given to the agent, collapsed to one muted line.
class ContextLine extends StatelessWidget {
  const ContextLine({super.key, required this.item, required this.open, this.onToggle});
  final ContextItem item;
  final bool open;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final excerpt = item.kind == ContextKind.compactSummary ? compactExcerpt(item.text) : '';
    if (item.kind == ContextKind.memory) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: InkWell(
              onTap: onToggle,
              child: _Pill(contextSummary(item), color: context.feed.secondary),
            ),
          ),
          if (open) ...[
            const SizedBox(height: FeedSpace.s1),
            _capped(context, SelectableText(item.text, style: _mono(context))),
          ],
        ],
      );
    }
    return CollapsibleLine(
      open: open,
      onToggle: onToggle,
      summary: Text.rich(
        TextSpan(children: [
          TextSpan(text: contextSummary(item)),
          if (excerpt.isNotEmpty && !open)
            TextSpan(text: '  $excerpt', style: const TextStyle(fontStyle: FontStyle.italic)),
        ]),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _small(context),
      ),
      body: () => _capped(
        context,
        item.kind == ContextKind.compactSummary || item.kind == ContextKind.continuation
            ? FeedMarkdown(item.text, style: context.feedProse.copyWith(fontSize: 13))
            : SelectableText(item.text, style: _mono(context)),
      ),
    );
  }
}

/// Another agent's message: "▸ 📥 From X [tier] [delivery]", opening to its
/// body, its marker and the raw message.
class JektView extends StatefulWidget {
  const JektView({super.key, required this.jekt, required this.open, this.onToggle});
  final Jekt jekt;
  final bool open;
  final VoidCallback? onToggle;

  @override
  State<JektView> createState() => _JektViewState();
}

class _JektViewState extends State<JektView> {
  bool _raw = false;

  @override
  Widget build(BuildContext context) {
    final j = widget.jekt;
    final tierColor = switch (j.tier) {
      'sensitive' => context.feed.error,
      'info' => context.feed.secondary,
      _ => context.feed.accent,
    };
    // Nothing proved the sender: the desktop's rule (`unproven`, JektTags),
    // shown on the closed row too.
    final unproven = !j.trust.endsWith('-verified') && j.fields['SIG'] != 'expired';
    return CollapsibleLine(
      open: widget.open,
      onToggle: widget.onToggle,
      bar: j.sensitive ? context.feed.error : context.feed.accent,
      summary: Wrap(
        spacing: FeedSpace.s1,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text.rich(
            TextSpan(children: [
              const TextSpan(text: '📥 '),
              TextSpan(text: 'From ${j.from}', style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            style: context.feedProse.copyWith(fontSize: 13),
          ),
          _Pill('${jektTierIcons[j.tier] ?? ''} ${j.tier}', color: tierColor),
          _Pill(
            '${jektDeliveryIcons[j.delivery] ?? ''} ${j.delivery}',
            color: unproven ? context.feed.warningText : context.feed.secondary,
          ),
          if (unproven) _Pill(j.trust, color: context.feed.warningText),
        ],
      ),
      body: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _capped(context, SelectableText(j.body, style: context.feedProse.copyWith(fontSize: 13))),
          const SizedBox(height: FeedSpace.s1),
          Text(
            [
              'From: ${j.from}',
              'To: ${j.to}',
              'MSGID: ${j.msgId.isEmpty ? '—' : j.msgId}',
              'Trust: ${j.trust}',
              if (j.fields['SIG'] != null) 'Sig: ${j.fields['SIG']}',
              'Priority: ${j.priority}',
              if (j.sentAt != null) _when(j.sentAt!),
            ].join('  ·  '),
            style: _small(context).copyWith(fontSize: 11),
          ),
          InkWell(
            onTap: () => setState(() => _raw = !_raw),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text('${_raw ? '▾' : '▸'} Raw payload', style: _small(context).copyWith(fontSize: 11)),
            ),
          ),
          if (_raw) _capped(context, SelectableText(j.raw, style: _mono(context))),
        ],
      ),
    );
  }
}

/// A message that isn't the user's own words, boxed by where the computer
/// says it came from: "▸ 📥 Message from X", opening to its text. The user's
/// own turn is never drawn here (it is a [PromptBlock]); a message with no
/// signed origin is a quiet "Earlier message". A colour marks a trust
/// problem only: a sender nothing proved, a signature that did not hold.
class OriginView extends StatelessWidget {
  const OriginView({super.key, required this.item, required this.open, this.onToggle});
  final OriginItem item;
  final bool open;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final o = item.origin;
    final trust = o?.trust;
    final sig = o?.sig;
    final bar = switch (item.look.kind) {
      ContainerKind.agent || ContainerKind.service => context.feed.accent,
      _ => context.feed.border,
    };
    final excerpt = item.text.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).firstOrNull ?? '';
    return CollapsibleLine(
      open: open,
      onToggle: onToggle,
      bar: bar,
      summary: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: FeedSpace.s1,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text.rich(
                TextSpan(children: [
                  TextSpan(text: '${item.look.icon} '),
                  TextSpan(text: item.look.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                ]),
                style: context.feedProse.copyWith(fontSize: 13),
              ),
              if (trust != null)
                _Pill(trust, color: trust.endsWith('-verified') ? context.feed.secondary : context.feed.warningText),
              if (sig != null)
                _Pill(
                  sig == 'verified' ? 'signed' : 'signature invalid',
                  color: sig == 'verified' ? context.feed.secondary : context.feed.warningText,
                ),
              if (item.detail != null) Text(item.detail!, style: _small(context).copyWith(fontSize: 11)),
              if (item.late != null) Text(item.late!, style: _small(context).copyWith(fontSize: 11)),
            ],
          ),
          if (!open && excerpt.isNotEmpty)
            Text(
              excerpt,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _small(context).copyWith(fontStyle: FontStyle.italic),
            ),
        ],
      ),
      body: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Text only: a message is never read as markup.
          _capped(context, SelectableText(item.text, style: context.feedProse.copyWith(fontSize: 13))),
          if (item.attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: FeedSpace.s1),
              child: Text('📎 ${item.attachments.join(', ')}', style: _small(context).copyWith(fontSize: 11)),
            ),
        ],
      ),
    );
  }
}

String _when(DateTime t) {
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
}

class _Pill extends StatelessWidget {
  const _Pill(this.label, {required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: feedTint(color, 0.16),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label, style: _small(context).copyWith(fontSize: 11, color: color)),
      );
}

Color noticeColor(NoticeTone tone, FeedPalette f) => switch (tone) {
      NoticeTone.info => f.secondary,
      NoticeTone.warn => f.warningText,
      NoticeTone.error => f.errorText,
    };

/// An AgentMux note: a centred divider with its label, and a detail line.
class NoticeDivider extends StatelessWidget {
  const NoticeDivider({super.key, required this.item});
  final NoticeItem item;

  @override
  Widget build(BuildContext context) {
    final color = noticeColor(item.tone, context.feed);
    final detail = item.detail;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: FeedSpace.s1),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Divider(color: context.feed.border)),
              const SizedBox(width: FeedSpace.s2),
              Flexible(
                flex: 4,
                child: Text(
                  item.label,
                  textAlign: TextAlign.center,
                  style: _small(context).copyWith(fontSize: 11, color: color),
                ),
              ),
              const SizedBox(width: FeedSpace.s2),
              Expanded(child: Divider(color: context.feed.border)),
            ],
          ),
          if (detail != null && detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                detail,
                textAlign: TextAlign.center,
                style: _small(context).copyWith(fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

/// The turn's error: "Error" or "HTTP 401" and the message, on a red tint.
class ErrorBlock extends StatelessWidget {
  const ErrorBlock({super.key, required this.item});
  final ErrorItem item;

  @override
  Widget build(BuildContext context) {
    final code = item.code;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: FeedSpace.s2, vertical: 6),
      decoration: BoxDecoration(
        color: feedTint(context.feed.error, 0.08),
        border: Border(left: BorderSide(color: context.feed.error, width: 2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            code == null ? 'Error' : 'HTTP $code',
            style: context.feedCode.copyWith(color: context.feed.errorText, fontWeight: FontWeight.w700),
          ),
          SelectableText(item.message, style: _small(context).copyWith(fontSize: 13)),
        ],
      ),
    );
  }
}

/// What AgentMux gave the agent: a title line that opens to one row per
/// item.
class DeliveryCard extends StatelessWidget {
  const DeliveryCard({super.key, required this.item, required this.open, this.onToggle});
  final DeliveryItem item;
  final bool open;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = item.entries.fold<int>(0, (n, e) => n + e.tokens);
    return CollapsibleLine(
      open: open,
      onToggle: onToggle,
      summary: Text(
        '📥 ${item.title}${tokens > 0 ? '  ~${formatTokens(tokens)} tok (est.)' : ''}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: _small(context),
      ),
      body: () => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in item.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(
                children: [
                  Text('${e.icon} ', style: _small(context)),
                  Expanded(
                    child: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: _small(context).copyWith(color: context.feed.text)),
                  ),
                  const SizedBox(width: FeedSpace.s1),
                  _Pill(e.chip, color: context.feed.secondary),
                  if (e.cut) ...[
                    const SizedBox(width: FeedSpace.s1),
                    _Pill('cut', color: context.feed.warningText),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// An AskUserQuestion that was answered: the question as Markdown, the
/// answer as the user's input block, as the desktop shows it.
({String question, String answer})? answeredQuestion(ToolCallItem tool) {
  if (tool.name != 'AskUserQuestion' || tool.state != ToolState.done) return null;
  final result = tool.result;
  if (result == null) return null;
  final qs = tool.input['questions'];
  final questions = <String>[
    if (qs is List)
      for (final q in qs)
        if (q is Map && q['question'] is String) q['question'] as String,
  ];
  if (questions.isEmpty) return null;
  final pairs = RegExp(r'"([^"]*)"="([^"]*)"').allMatches(result).toList();
  final answer = pairs.isEmpty
      ? result.trim()
      : pairs.map((m) => pairs.length == 1 ? m[2]! : '${m[1]}: ${m[2]}').join('\n');
  return (question: questions.join('\n\n'), answer: answer);
}
