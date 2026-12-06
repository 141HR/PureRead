import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/source_lab/replace_rules_controller.dart';
import '../../application/source_lab/replace_rules_state.dart';
import '../../application/source_lab/source_debug_controller.dart';
import '../../application/source_lab/source_debug_state.dart';
import '../../application/source_lab/sources_controller.dart';
import '../../application/source_lab/sources_state.dart';
import '../../domain/domain.dart';
import '../theme/layout_breakpoints.dart';

part 'widgets/replace_rule_dialogs.dart';
part 'widgets/replace_rules_tab.dart';
part 'widgets/source_debug_tab.dart';
part 'widgets/source_filter_widgets.dart';
part 'widgets/sources_manage_tab.dart';

/// Adaptive book source management, visual debugger, and content sanitization
/// workbench organized into 3 tabs:
/// 书源管理 / 书源调试台 / 正文净化规则.
class SourcesPage extends ConsumerStatefulWidget {
  const SourcesPage({super.key});

  @override
  ConsumerState<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends ConsumerState<SourcesPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  void _openDebugForSource(String sourceId) {
    ref.read(sourceDebugControllerProvider.notifier).selectSource(sourceId);
    _tabController.animateTo(1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('书源工作台'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const <Tab>[
            Tab(text: '书源管理'),
            Tab(text: '书源调试台'),
            Tab(text: '正文净化规则'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: <Widget>[
          _SourcesManageTab(onDebugSource: _openDebugForSource),
          const _SourceDebugTab(),
          const _ReplaceRulesTab(),
        ],
      ),
    );
  }
}
