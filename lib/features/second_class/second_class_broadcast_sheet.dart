import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/auth/auth_exceptions.dart';
import '../../core/design/prism.dart';
import 'second_class_controller.dart';
import 'second_class_detail_page.dart';
import 'second_class_models.dart';
import 'second_class_widgets.dart';

/// 主动展示「二课最新可报名活动」Prism 底部弹窗。
///
/// 支持点击卡片进入原生详情页、弹窗内一键报名（需提交材料的活动自动引导至详情页）、
/// 「今日不再提示」静默以及一键跳转至活动广场「可报名」频道。
Future<void> showSecondClassBroadcastSheet(
  BuildContext context, {
  required SecondClassController controller,
  required List<SecondClassActivity> activities,
  VoidCallback? onViewAllEligible,
  bool markSeen = true,
}) {
  if (activities.isEmpty) return Future<void>.value();
  if (markSeen) {
    unawaited(
      controller.markBroadcastSeen(
        activities.map((SecondClassActivity a) => a.id),
      ),
    );
  }
  return showPrismSheet<void>(
    context: context,
    title: '二课最新可报名活动',
    builder: (BuildContext sheetCtx) => _SecondClassBroadcastSheetBody(
      controller: controller,
      activities: activities,
      onViewAllEligible: onViewAllEligible,
    ),
  );
}

class _SecondClassBroadcastSheetBody extends StatefulWidget {
  const _SecondClassBroadcastSheetBody({
    required this.controller,
    required this.activities,
    this.onViewAllEligible,
  });

  final SecondClassController controller;
  final List<SecondClassActivity> activities;
  final VoidCallback? onViewAllEligible;

  @override
  State<_SecondClassBroadcastSheetBody> createState() =>
      _SecondClassBroadcastSheetBodyState();
}

class _SecondClassBroadcastSheetBodyState
    extends State<_SecondClassBroadcastSheetBody> {
  late final List<SecondClassActivity> _items = List<SecondClassActivity>.from(
    widget.activities,
  );
  final Set<String> _enrollingIds = <String>{};

  void _showSnack(String message) {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openDetail(int index) async {
    final SecondClassActivity current = _items[index];
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => SecondClassDetailPage(
          controller: widget.controller,
          activity: current,
        ),
      ),
    );
    if (!mounted) return;
    // 若用户在详情页完成了报名/收藏，回写当前列表展示状态
    for (final SecondClassActivity cached in <SecondClassActivity>[
      ...widget.controller.latestBroadcastActivities,
      ...widget.controller.squareActivities,
    ]) {
      if (cached.id == current.id) {
        setState(() => _items[index] = cached);
        break;
      }
    }
  }

  Future<void> _quickEnrol(int index) async {
    final SecondClassActivity act = _items[index];
    if (act.id.isEmpty || act.isEnrolled || _enrollingIds.contains(act.id)) {
      return;
    }
    if (act.requiresMaterial || act.isEnrolUpcomingAt()) {
      await _openDetail(index);
      return;
    }

    setState(() => _enrollingIds.add(act.id));
    try {
      final String msg = await widget.controller.enrolActivity(act.id);
      if (!mounted) return;
      final SecondClassActivity updated = act.copyWith(
        isEnrolled: true,
        enrolStatusText: '已报名',
        enrolledCount: act.enrolledCount + 1,
      );
      setState(() => _items[index] = updated);
      widget.controller.updateCachedActivity(updated);
      _showSnack(msg);
    } on CampusException catch (e) {
      if (mounted) _showSnack(e.message);
    } catch (_) {
      if (mounted) _showSnack('报名失败，可点击活动卡片进入详情页重试');
    } finally {
      if (mounted) {
        setState(() => _enrollingIds.remove(act.id));
      }
    }
  }

  Future<void> _muteToday() async {
    await widget.controller.muteBroadcastForToday();
    if (!mounted) return;
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    Navigator.of(context).pop();
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('今天不再自动弹窗播报二课活动，明日自动恢复')),
      );
  }

  @override
  Widget build(BuildContext context) {
    final PrismPalette p = PrismPalette.of(context);
    final double maxListHeight = (MediaQuery.sizeOf(context).height * 0.52)
        .clamp(220.0, 460.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PrismBlock(
            color: p.accentContainer,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.campaign_rounded,
                  size: 20,
                  color: p.onAccentContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '发现 ${_items.length} 项最新可报名活动',
                        style: PrismTypography.subheadline.copyWith(
                          color: p.onAccentContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '已按你的资格与名额实时筛选 · 点击卡片看详情或直接报名',
                        style: PrismTypography.caption2.copyWith(
                          color: p.onAccentContainer.withValues(alpha: 0.85),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxListHeight),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (BuildContext context, int index) {
                  final SecondClassActivity act = _items[index];
                  final bool enrolling = _enrollingIds.contains(act.id);
                  return _BroadcastActivityTile(
                    activity: act,
                    enrolling: enrolling,
                    onTapCard: () => unawaited(_openDetail(index)),
                    onTapAction: () => unawaited(_quickEnrol(index)),
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: OutlinedButton(
                  onPressed: () => unawaited(_muteToday()),
                  child: const Text(
                    '今日不再提示',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.onViewAllEligible?.call();
                  },
                  icon: Icon(
                    widget.onViewAllEligible != null
                        ? Icons.explore_outlined
                        : Icons.check_rounded,
                    size: 17,
                  ),
                  label: Text(
                    widget.onViewAllEligible != null ? '查看全部可报名' : '我知道了',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BroadcastActivityTile extends StatelessWidget {
  const _BroadcastActivityTile({
    required this.activity,
    required this.enrolling,
    required this.onTapCard,
    required this.onTapAction,
  });

  final SecondClassActivity activity;
  final bool enrolling;
  final VoidCallback onTapCard;
  final VoidCallback onTapAction;

  @override
  Widget build(BuildContext context) {
    final PrismPalette p = PrismPalette.of(context);
    final FiveEduCategory? cat = activity.category;
    final Color? catColor = cat?.colorOn(p);

    final String creditBadge = activity.creditSummaryBadge;
    final bool isNumericHours =
        !creditBadge.contains('档认定') &&
        RegExp(r'^\d+(?:\.\d+)?\s*学时$').hasMatch(creditBadge);
    final String creditLabel = isNumericHours && !creditBadge.startsWith('+')
        ? '+$creditBadge'
        : creditBadge;

    final bool enrolUpcoming = activity.isEnrolUpcomingAt();
    final String enrolStartText = formatCompactSecondClassTime(
      activity.enrolStart,
    );
    final String enrolEndText = formatCompactSecondClassTime(activity.enrolEnd);
    final String startText = formatCompactSecondClassTime(activity.startTime);
    final String timeLine = enrolUpcoming && enrolStartText.isNotEmpty
        ? '开放报名 $enrolStartText'
        : (enrolEndText.isNotEmpty
              ? '报名截止 $enrolEndText'
              : (startText.isNotEmpty ? '活动时间 $startText' : ''));

    final String quotaText = activity.capacity > 0
        ? '${activity.enrolledCount}/${activity.capacity}人'
        : (activity.enrolledCount > 0 ? '已报 ${activity.enrolledCount}人' : '');

    return PrismBlock(
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      onTap: onTapCard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              if (cat != null && catColor != null)
                PrismStatusChip(
                  label: cat.label,
                  backgroundColor: catColor.withValues(alpha: 0.14),
                  foregroundColor: catColor,
                ),
              if (creditLabel.isNotEmpty)
                PrismStatusChip(
                  label: creditLabel,
                  backgroundColor: p.surfaceCard,
                  foregroundColor: p.textPrimary,
                ),
              if (quotaText.isNotEmpty)
                PrismStatusChip(
                  label: quotaText,
                  backgroundColor: p.accentContainer,
                  foregroundColor: p.onAccentContainer,
                ),
              if (activity.requiresMaterial)
                PrismStatusChip(
                  label: '需提交材料',
                  backgroundColor: p.warningContainer,
                  foregroundColor: p.onWarningContainer,
                ),
              if (enrolUpcoming)
                PrismStatusChip(
                  label: '即将开放',
                  backgroundColor: p.surfaceCard,
                  foregroundColor: p.accent,
                ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            activity.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: PrismTypography.subheadline.copyWith(
              color: p.textPrimary,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          if (timeLine.isNotEmpty || activity.location.isNotEmpty) ...<Widget>[
            const SizedBox(height: 5),
            Wrap(
              spacing: 10,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (timeLine.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.schedule_rounded,
                        size: 13,
                        color: p.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        timeLine,
                        style: PrismTypography.caption2.copyWith(
                          color: p.textSecondary,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ],
                  ),
                if (activity.location.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.location_on_outlined,
                        size: 13,
                        color: p.textTertiary,
                      ),
                      const SizedBox(width: 3),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          activity.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PrismTypography.caption2.copyWith(
                            color: p.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  activity.organizer.isNotEmpty
                      ? activity.organizer
                      : '点击查看活动详情',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PrismTypography.caption2.copyWith(
                    color: p.textTertiary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (activity.isEnrolled)
                PrismStatusChip(
                  label: '已报名',
                  icon: Icons.check_circle_outline_rounded,
                  backgroundColor: p.successContainer,
                  foregroundColor: p.onSuccessContainer,
                )
              else if (activity.requiresMaterial)
                FilledButton.tonal(
                  onPressed: onTapAction,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                  ),
                  child: const Text('去提交材料'),
                )
              else if (enrolUpcoming)
                FilledButton.tonal(
                  onPressed: onTapAction,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                  ),
                  child: const Text('查看详情'),
                )
              else
                FilledButton.tonal(
                  onPressed: enrolling ? null : onTapAction,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: const Size(0, 32),
                  ),
                  child: enrolling
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: p.accent,
                          ),
                        )
                      : const Text('一键报名'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
