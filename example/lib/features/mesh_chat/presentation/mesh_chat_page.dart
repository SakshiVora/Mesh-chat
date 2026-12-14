import 'package:flutter/material.dart';

import '../application/mesh_chat_session.dart';
import 'widgets/chat_avatar.dart';
import 'widgets/message_bubble.dart';
import 'widgets/mesh_peers_sheet.dart';

class MeshChatPage extends StatefulWidget {
  const MeshChatPage({super.key});

  @override
  State<MeshChatPage> createState() => _MeshChatPageState();
}

class _MeshChatPageState extends State<MeshChatPage>
    with WidgetsBindingObserver {
  static const _maxNameLength = 32;
  final _session = MeshChatSession();
  final _composer = TextEditingController();
  final _drafts = <String?, String>{};
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_refresh);
  }

  void _refresh() => setState(() {});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _session.resumeDiscovery();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.dispose();
    _composer.dispose();
    super.dispose();
  }

  Future<void> _editName() async {
    var name = _session.displayName!;
    final updated = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Your display name'),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          maxLength: _maxNameLength,
          onChanged: (value) => name = value,
          onFieldSubmitted: (_) => Navigator.pop(dialogContext, name.trim()),
          decoration: const InputDecoration(
            labelText: 'Name shown to nearby peers',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, name.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (mounted && updated != null) await _session.rename(updated);
  }

  Future<void> _clearNearby() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Clear Nearby Chat?'),
        content: const Text(
          'This clears the shared room history on this device. Other devices keep their own history.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Clear chat'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    if (await _session.clearNearby() && mounted) {
      _drafts.remove(null);
      if (_session.peerId == null) _composer.clear();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Nearby Chat cleared')));
    }
  }

  Future<void> _send() async {
    final text = _composer.text.trim();
    if (text.isEmpty || !_session.isRunning || _sending || _session.busy) {
      return;
    }
    if (!_session.fitsMessage(text)) {
      _session.reportError('This message is too long.');
      return;
    }
    final target = _session.peerId;
    setState(() => _sending = true);
    _session.reportError(null);
    _composer.clear();
    try {
      await _session.sendText(text, targetId: target);
    } catch (_) {
      if (!mounted) return;
      _session.reportError('Could not queue the message.');
      if (_session.peerId == target && _composer.text.isEmpty) {
        _composer.text = text;
      } else if (_session.peerId != target) {
        _drafts.putIfAbsent(target, () => text);
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _selectConversation(String? peer) {
    if (_session.peerId == peer) return;
    _drafts[_session.peerId] = _composer.text;
    _composer.text = _drafts[peer] ?? '';
    _session.selectConversation(peer);
  }

  Future<void> _openMeshPeers() async {
    final peerId = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => ListenableBuilder(
        listenable: _session,
        builder: (_, _) => MeshPeersSheet(
          peers: _session.meshPeers,
          localId: _session.userId,
          distances: _session.distances,
          sharingLocation: _session.sharingLocation,
          locationError: _session.locationError,
          onShareLocation:
              _session.sharingLocation || !_session.hasActiveTransport
              ? null
              : _session.shareLocation,
        ),
      ),
    );
    if (mounted && peerId != null) _selectConversation(peerId);
  }

  Future<void> _openChats() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (sheetContext) => ListenableBuilder(
        listenable: _session,
        builder: (context, child) {
          final peers = _session.peers;
          final activeIds = _session.meshPeers
              .map((peer) => peer.node.id)
              .toSet();
          void select(String? peer) {
            _selectConversation(peer);
            Navigator.pop(sheetContext);
          }

          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  child: Text(
                    'Conversations',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                ListTile(
                  leading: const ChatAvatar(icon: Icons.groups_outlined),
                  title: const Text('Mesh Chat'),
                  subtitle: const Text('Shared room'),
                  selected: _session.peerId == null,
                  onTap: () => select(null),
                ),
                for (final peer in peers)
                  ListTile(
                    leading: ChatAvatar(name: peer.value),
                    title: Text(peer.value),
                    subtitle: Text(
                      activeIds.contains(peer.key)
                          ? 'In mesh'
                          : 'Previously seen',
                    ),
                    trailing: _session.isUnread(peer.key)
                        ? const Badge(label: Text('New'))
                        : const Icon(Icons.chevron_right),
                    selected: _session.peerId == peer.key,
                    onTap: () => select(peer.key),
                  ),
                if (peers.isEmpty)
                  const ListTile(
                    title: Text(
                      'One-to-one chats appear as devices join the mesh.',
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final messages = _session.conversationMessages;
    final peerId = _session.peerId;
    final name = _session.displayName;
    final title = peerId == null
        ? 'Mesh Chat'
        : _session.peerName(peerId) ?? 'Peer';

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                  child: Row(
                    children: [
                      if (peerId != null)
                        IconButton(
                          tooltip: 'Back to Mesh Chat',
                          onPressed: () => _selectConversation(null),
                          icon: const Icon(Icons.arrow_back),
                        )
                      else
                        const Padding(
                          padding: EdgeInsets.only(left: 8, right: 10),
                          child: ChatAvatar(
                            icon: Icons.hub_outlined,
                            radius: 21,
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              peerId == null
                                  ? 'Shared room'
                                  : 'One-to-one · Bluetooth and mesh',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Conversations',
                        onPressed: _openChats,
                        icon: Badge(
                          isLabelVisible: _session.hasUnreadPeers,
                          child: const Icon(Icons.forum_outlined),
                        ),
                      ),
                      if (peerId == null)
                        PopupMenuButton<String>(
                          tooltip: 'Nearby Chat options',
                          onSelected: (_) => _clearNearby(),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'clear',
                              enabled: _session.canClearNearby,
                              child: const Text('Clear Nearby Chat'),
                            ),
                          ],
                        ),
                      IconButton(
                        tooltip: name == null
                            ? 'Your profile'
                            : 'Edit name · $name',
                        onPressed: name == null || _session.busy
                            ? null
                            : _editName,
                        icon: ChatAvatar(name: name, radius: 16),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Material(
                    color: colors.surfaceContainer,
                    borderRadius: BorderRadius.circular(16),
                    clipBehavior: Clip.antiAlias,
                    child: ListTile(
                      dense: true,
                      leading: Icon(
                        _session.hasActiveTransport
                            ? Icons.bluetooth_connected
                            : Icons.bluetooth,
                        color: _session.hasActiveTransport
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      title: Text(_session.connectionStatus),
                      subtitle: _session.hasActiveTransport
                          ? Text('${_session.meshPeerCount} in mesh')
                          : null,
                      trailing:
                          _session.hasActiveTransport ||
                              _session.permissionDenied
                          ? const Icon(Icons.chevron_right)
                          : null,
                      onTap: _session.permissionDenied
                          ? _session.retryPermission
                          : _session.hasActiveTransport
                          ? _openMeshPeers
                          : null,
                    ),
                  ),
                ),
                if (peerId != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                    child: Text(
                      'Mesh members can read relayed traffic.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                Expanded(
                  child: messages.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ChatAvatar(
                                  icon: peerId == null
                                      ? Icons.forum_outlined
                                      : Icons.chat_bubble_outline,
                                  radius: 30,
                                ),
                                const SizedBox(height: 14),
                                Text(
                                  'No messages yet',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  !_session.isRunning
                                      ? 'Mesh Chat connects when Bluetooth is available.'
                                      : peerId == null
                                      ? 'Send a message to the shared room.'
                                      : 'Start a conversation with $title.',
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          key: PageStorageKey(peerId ?? 'mesh-room'),
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                          itemCount: messages.length,
                          itemBuilder: (context, index) {
                            final message = messages[index];
                            final day = message.createdAt.toLocal();
                            final older = index + 1 < messages.length
                                ? messages[index + 1].createdAt.toLocal()
                                : null;
                            return Column(
                              key: ValueKey(message.id),
                              children: [
                                if (older == null ||
                                    !DateUtils.isSameDay(day, older))
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 10,
                                    ),
                                    child: Text(
                                      MaterialLocalizations.of(
                                        context,
                                      ).formatMediumDate(day),
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                MessageBubble(
                                  message: message,
                                  mine: message.senderId == _session.userId,
                                  showSender: peerId == null,
                                ),
                              ],
                            );
                          },
                        ),
                ),
                if (_session.error case final error?)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(error, style: TextStyle(color: colors.error)),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _composer,
                          minLines: 1,
                          maxLines: 5,
                          keyboardType: TextInputType.multiline,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: InputDecoration(
                            hintText: peerId == null
                                ? 'Message the mesh'
                                : 'Message $title',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder(
                        valueListenable: _composer,
                        builder: (context, value, child) => IconButton.filled(
                          tooltip: 'Send message',
                          style: IconButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed:
                              _session.isRunning &&
                                  !_session.busy &&
                                  !_sending &&
                                  value.text.trim().isNotEmpty
                              ? _send
                              : null,
                          icon: child!,
                        ),
                        child: const Icon(Icons.arrow_upward_rounded),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
