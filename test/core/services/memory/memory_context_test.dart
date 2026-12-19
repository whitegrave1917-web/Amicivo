import 'package:flutter_test/flutter_test.dart';
import 'package:Cuplivo/core/models/memory_entry.dart';
import 'package:Cuplivo/core/services/memory/memory_context.dart';

void main() {
  MemoryContext context(
    String text, {
    MemoryScope scope = MemoryScope.global,
  }) => MemoryContext(
    assistantId: 'a',
    blocks: [
      MemoryContextBlock(
        source: MemoryContextSource.memory,
        scope: scope,
        assistantId: scope == MemoryScope.assistant ? 'a' : null,
        content: text,
      ),
    ],
  );

  test('content identity includes provenance and scope and is stable', () {
    final first = context('hello');
    expect(first.contentVersion, hasLength(64));
    expect(first.contentVersion, context('hello').contentVersion);
    expect(first.contentVersion, isNot(context('changed').contentVersion));
    expect(
      first.contentVersion,
      isNot(context('hello', scope: MemoryScope.assistant).contentVersion),
    );
    expect(() => first.blocks.add(first.blocks.first), throwsUnsupportedError);
    final profile = MemoryContext(
      assistantId: 'a',
      blocks: [
        const MemoryContextBlock(
          source: MemoryContextSource.profile,
          scope: MemoryScope.global,
          content: 'hello',
        ),
      ],
    );
    expect(first.contentVersion, isNot(profile.contentVersion));
    expect(first.formatVersion, 1);
  });

  test('unavailable, empty and disabled states have distinct effects', () {
    final old = [const MemoryCarrier(revisionId: 'old', prefix: 'old')];
    final unavailable = planMemorySnapshot(
      context: null,
      enabled: true,
      carriers: old,
      lastUserId: 'new',
      renderedPrefix: null,
    );
    expect(unavailable.staleCarrierIds, isEmpty);
    expect(unavailable.injectIntoId, isNull);
    final empty = MemoryContext(assistantId: 'a', blocks: const []);
    final cleared = planMemorySnapshot(
      context: empty,
      enabled: true,
      carriers: old,
      lastUserId: 'new',
      renderedPrefix: '',
    );
    expect(cleared.staleCarrierIds, {'old'});
    final disabled = planMemorySnapshot(
      context: null,
      enabled: false,
      carriers: old,
      lastUserId: 'new',
      renderedPrefix: null,
    );
    expect(disabled.staleCarrierIds, {'old'});
  });

  test('preserves matching carrier and migrates a changed snapshot', () {
    final old = [const MemoryCarrier(revisionId: 'old', prefix: 'prefix')];
    final unchanged = planMemorySnapshot(
      context: context('hello'),
      enabled: true,
      carriers: old,
      lastUserId: 'new',
      renderedPrefix: 'prefix',
    );
    expect(unchanged.injectIntoId, isNull);
    expect(unchanged.staleCarrierIds, isEmpty);
    final changed = planMemorySnapshot(
      context: context('new'),
      enabled: true,
      carriers: old,
      lastUserId: 'new',
      renderedPrefix: 'new prefix',
    );
    expect(changed.injectIntoId, 'new');
    expect(changed.staleCarrierIds, {'old'});
  });
  test(
    'legacy snapshots retain unknown scope and can be restored after re-enable',
    () {
      final legacy = MemoryContext.fromFrozenSnapshot(
        assistantId: 'a',
        prefix: 'old snapshot',
      );
      expect(legacy.blocks.single.source, MemoryContextSource.frozenSnapshot);
      expect(legacy.blocks.single.scope, isNull);
      final carrier = MemoryCarrier(
        revisionId: 'old',
        prefix: legacy.blocks.single.content,
      );
      final disabled = planMemorySnapshot(
        context: null,
        enabled: false,
        carriers: [carrier],
        lastUserId: 'new',
        renderedPrefix: null,
      );
      expect(disabled.staleCarrierIds, {'old'});
      final enabled = planMemorySnapshot(
        context: context('hello'),
        enabled: true,
        carriers: [carrier],
        lastUserId: 'new',
        renderedPrefix: 'old snapshot',
      );
      expect(enabled.injectIntoId, isNull);
      expect(enabled.staleCarrierIds, isEmpty);
    },
  );
}
