/// Module-driven shell tabs — the mobile mirror of the web module registry.
///
/// Branches stay registered in `app_router.dart`; only the tabs are filtered. The mapping from
/// visible tab to branch index is explicit, because `StatefulNavigationShell.goBranch` takes a
/// branch index, not a position in the filtered list.
library;

/// A tab the shell may show. `moduleKey == null` means always available.
class ModuleTab {
  const ModuleTab({
    required this.id,
    required this.branchIndex,
    this.moduleKey,
  });

  final String id;
  final int branchIndex;
  final String? moduleKey;
}

/// Every registered branch, in router order.
const List<ModuleTab> allModuleTabs = [
  ModuleTab(id: 'dashboard', branchIndex: 0),
  ModuleTab(id: 'reports', branchIndex: 1, moduleKey: 'rapportini'),
  ModuleTab(id: 'cantieri', branchIndex: 2, moduleKey: 'cantieri'),
  ModuleTab(id: 'calendario', branchIndex: 3, moduleKey: 'pianificazione'),
  ModuleTab(id: 'altro', branchIndex: 4),
];

/// Tabs to render, given the entitlement predicate. Hidden modules are an office-shell
/// preference (`/auth/me hiddenModules`) and deliberately do not remove a field tab.
List<ModuleTab> visibleModuleTabs(bool Function(String moduleKey) isOffered) =>
    allModuleTabs
        .where((tab) => tab.moduleKey == null || isOffered(tab.moduleKey!))
        .toList(growable: false);

/// Position in [tabs] of the branch currently mounted, or 0 when that branch is not visible.
int tabPositionForBranch(List<ModuleTab> tabs, int branchIndex) {
  final index = tabs.indexWhere((tab) => tab.branchIndex == branchIndex);
  return index < 0 ? 0 : index;
}
