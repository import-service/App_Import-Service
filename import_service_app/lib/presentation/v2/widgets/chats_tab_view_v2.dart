import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/extensions/navigation_context.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/domain/entities/chat_list_item.dart';
import 'package:import_service_app/presentation/bloc/car_inventory/car_inventory_cubit.dart';
import 'package:import_service_app/presentation/bloc/car_inventory/car_inventory_state.dart';
import 'package:import_service_app/presentation/bloc/chat_list/chat_list_cubit.dart';
import 'package:import_service_app/presentation/bloc/chat_list/chat_list_state.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_state.dart';
import 'package:import_service_app/presentation/v2/widgets/car_thumbnail_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';

class ChatsTabViewV2 extends StatefulWidget {
  const ChatsTabViewV2({super.key});

  @override
  State<ChatsTabViewV2> createState() => _ChatsTabViewV2State();
}

class _ChatsTabViewV2State extends State<ChatsTabViewV2> {
  String _query = '';

  Future<void> _openChat(ChatListItem item) async {
    sl<RequestChatUnreadCubit>().clearUnread(item.listKey);
    if (item.isOrgChat) {
      await context.pushOrgChat();
    } else if (item.isSvhChat) {
      await context.pushSvhRequestChat(
        item.requestId,
        svhManagerId: item.svhManagerId,
      );
    } else {
      await context.pushRequestChat(item.requestId);
    }
    if (mounted) await sl<ChatListCubit>().load();
  }

  @override
  Widget build(BuildContext context) {
    final strings = sl<JsonStringsService>();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppThemeV2.screenPadding),
      child: Column(
        children: [
          V2SearchField(
            hint: strings.v2ChatsSearch,
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: BlocBuilder<ChatListCubit, ChatListState>(
              bloc: sl<ChatListCubit>(),
              builder: (context, state) {
                if (state.isLoading && state.items.isEmpty) {
                  return const Center(child: CircularProgressIndicator());
                }
                return BlocBuilder<
                  RequestChatUnreadCubit,
                  RequestChatUnreadState
                >(
                  bloc: sl<RequestChatUnreadCubit>(),
                  builder: (context, unread) {
                    return BlocBuilder<CarInventoryCubit, CarInventoryState>(
                      bloc: sl<CarInventoryCubit>(),
                      builder: (context, inventory) =>
                          _buildList(strings, state, unread, {
                            for (final car in inventory.items)
                              car.id: carThumbnailUrlV2(car),
                          }),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList(
    JsonStringsService strings,
    ChatListState state,
    RequestChatUnreadState unread,
    Map<String, String?> thumbnails,
  ) {
    final theme = Theme.of(context);
    final palette = AppThemeV2.colors(theme.brightness);
    final org = state.items.where((item) => item.isOrgChat).firstOrNull;
    final items = state.items
        .where(
          (item) =>
              !item.isOrgChat &&
              v2MatchesSearch(_query, [
                item.individualFullName,
                item.managerFullName,
                item.displayCarLine,
                item.vin,
                item.lastText,
              ]),
        )
        .toList(growable: false);
    return RefreshIndicator(
      onRefresh: sl<ChatListCubit>().load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          if (org != null)
            SliverToBoxAdapter(
              child: V2OfficeBanner(
                onTap: () => _openChat(org),
                child: Row(
                  children: [
                    const Icon(
                      Icons.chat_bubble_outline_rounded,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            strings.orgChatTitle,
                            style: theme.textTheme.titleLarge?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            strings.v2ContactManager,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (unread.has(org.listKey)) const V2UnreadDot(),
                    const Icon(Icons.chevron_right, color: Colors.white),
                  ],
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: org == null ? 0 : 20, bottom: 12),
              child: Text(
                strings.v2ChatsByRequest,
                style: theme.textTheme.titleMedium,
              ),
            ),
          ),
          if (items.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Text(
                  state.error ?? strings.chatsEmpty,
                  textAlign: TextAlign.center,
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                final radius = BorderRadius.vertical(
                  top: index == 0
                      ? const Radius.circular(AppThemeV2.cardRadius)
                      : Radius.zero,
                  bottom: index == items.length - 1
                      ? const Radius.circular(AppThemeV2.cardRadius)
                      : Radius.zero,
                );
                final name =
                    (item.isSvhChat
                            ? item.managerFullName
                            : item.individualFullName)
                        ?.trim() ??
                    '';
                final vin = item.vin.trim();
                final subtitle = [
                  if (name.isNotEmpty && item.displayCarLine != '—')
                    item.displayCarLine,
                  if (vin.isNotEmpty) vin,
                ].join(' · ');
                final preview = item.lastText?.trim() ?? '';
                return Material(
                  color: palette.cardBackground,
                  borderRadius: radius,
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      ListTile(
                        onTap: () => _openChat(item),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        leading: CarThumbnailV2(
                          url: thumbnails[item.requestId],
                          width: 54,
                          height: 46,
                        ),
                        title: Text(
                          name.isEmpty ? item.displayCarLine : name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (subtitle.isNotEmpty)
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            Text(
                              preview.isEmpty
                                  ? strings.chatsNoPreview
                                  : preview,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                        trailing:
                            unread.has(item.listKey) ||
                                (item.isSvhChat && item.unread)
                            ? const V2UnreadDot()
                            : null,
                      ),
                      if (index < items.length - 1)
                        Divider(
                          height: 1,
                          color: palette.outline,
                          indent: 14,
                          endIndent: 14,
                        ),
                    ],
                  ),
                );
              },
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 18)),
        ],
      ),
    );
  }
}
