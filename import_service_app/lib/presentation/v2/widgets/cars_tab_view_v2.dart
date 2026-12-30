import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/core/extensions/navigation_context.dart';
import 'package:import_service_app/core/i18n/json_strings_service.dart';
import 'package:import_service_app/core/navigation/home_cars_navigation_controller.dart';
import 'package:import_service_app/core/themes/app_theme_v2.dart';
import 'package:import_service_app/domain/entities/car_list_item.dart';
import 'package:import_service_app/domain/entities/request_status.dart';
import 'package:import_service_app/domain/repositories/cars_repository.dart';
import 'package:import_service_app/presentation/bloc/car_inventory/car_inventory_cubit.dart';
import 'package:import_service_app/presentation/bloc/car_inventory/car_inventory_state.dart';
import 'package:import_service_app/presentation/bloc/request_attention/request_attention_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_attention/request_attention_state.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_chat_unread/request_chat_unread_state.dart';
import 'package:import_service_app/presentation/bloc/request_draft/request_draft_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_draft/request_draft_state.dart';
import 'package:import_service_app/presentation/helpers/request_attention_reconcile.dart';
import 'package:import_service_app/presentation/helpers/request_detail_pending_actions.dart';
import 'package:import_service_app/presentation/helpers/request_status_labels.dart';
import 'package:import_service_app/presentation/helpers/request_status_sub_type_labels.dart';
import 'package:import_service_app/presentation/models/demo_car.dart';
import 'package:import_service_app/presentation/v2/widgets/car_card_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/car_thumbnail_v2.dart';
import 'package:import_service_app/presentation/v2/widgets/v2_components.dart';
import 'package:import_service_app/presentation/widgets/bottom_sheets/request_drafts_bottom_sheet.dart';

Future<void> refreshCarsV2() async {
  await sl<CarsRepository>().listVehicles();
  reconcileRequestAttentionWithInventory();
}

class CarsTabViewV2 extends StatefulWidget {
  const CarsTabViewV2({super.key});

  @override
  State<CarsTabViewV2> createState() => _CarsTabViewV2State();
}

class _CarsTabViewV2State extends State<CarsTabViewV2> {
  final _navigation = sl<HomeCarsNavigationController>();
  String _query = '';
  int _selected = 0;
  bool _initialLoading = true;

  @override
  void initState() {
    super.initState();
    _navigation.addListener(_applyNavigationIntent);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      _applyNavigationIntent();
      try {
        await refreshCarsV2();
      } finally {
        if (mounted) setState(() => _initialLoading = false);
      }
    });
  }

  void _applyNavigationIntent() {
    final index = _navigation.statusFilterIndex;
    if (!mounted || index == null || index + 1 == _selected) return;
    setState(() => _selected = index + 1);
  }

  @override
  void dispose() {
    _navigation.removeListener(_applyNavigationIntent);
    super.dispose();
  }

  bool _matches(CarListItem car) {
    final matchesStatus = switch (_selected) {
      1 => requestStatusInWorkTab(car.status),
      2 => car.status == RequestStatus.inTransit,
      3 => requestStatusDeliveredTab(car.status),
      _ => true,
    };
    return matchesStatus &&
        v2MatchesSearch(_query, [
          car.displayCarLine,
          car.vin,
          car.ownerFullName,
          car.individualFullName,
          car.id,
          car.external1cId,
        ]);
  }

  @override
  Widget build(BuildContext context) {
    final strings = sl<JsonStringsService>();
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppThemeV2.screenPadding,
          ),
          child: Column(
            children: [
              V2UnderlineTabs(
                labels: [
                  strings.v2CarsAll,
                  strings.carStatusInWork,
                  strings.carStatusOnWay,
                  strings.v2CarsDelivered,
                ],
                selectedIndex: _selected,
                onSelect: (index) => setState(() => _selected = index),
              ),
              const SizedBox(height: 12),
              V2SearchField(
                hint: strings.v2CarsSearch,
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _initialLoading
                    ? const Center(child: CircularProgressIndicator())
                    : RefreshIndicator(
                        onRefresh: refreshCarsV2,
                        child: _buildList(strings),
                      ),
              ),
            ],
          ),
        ),
        BlocBuilder<RequestDraftCubit, RequestDraftState>(
          bloc: sl<RequestDraftCubit>(),
          builder: (context, state) {
            if (state.count == 0) return const SizedBox.shrink();
            return PositionedDirectional(
              start: AppThemeV2.screenPadding,
              bottom: 12,
              child: FloatingActionButton.extended(
                heroTag: null,
                onPressed: () => RequestDraftsBottomSheet.show(context),
                label: Text(strings.requestDraftsFab(state.count)),
                icon: const Icon(Icons.edit_note_outlined),
                backgroundColor: AppThemeV2.primaryBlue,
                foregroundColor: Colors.white,
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildList(JsonStringsService strings) {
    return BlocBuilder<CarInventoryCubit, CarInventoryState>(
      bloc: sl<CarInventoryCubit>(),
      builder: (context, inventory) {
        final cars = inventory.items.where(_matches).toList(growable: false);
        return BlocBuilder<RequestAttentionCubit, RequestAttentionState>(
          bloc: sl<RequestAttentionCubit>(),
          builder: (context, attention) {
            return BlocBuilder<RequestChatUnreadCubit, RequestChatUnreadState>(
              bloc: sl<RequestChatUnreadCubit>(),
              builder: (context, unread) {
                if (cars.isEmpty) {
                  return ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 72),
                        child: Text(
                          strings.carsNoDataText,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  );
                }
                return ListView.separated(
                  physics: const AlwaysScrollableScrollPhysics(),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.only(bottom: 76),
                  itemCount: cars.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final car = cars[index];
                    return CarCardV2(
                      key: ValueKey(car.id),
                      strings: strings,
                      photoUrl: carThumbnailUrlV2(car),
                      car: DemoCar(
                        id: car.id,
                        ownerFullName: car.ownerFullName,
                        carMake: car.carMake,
                        carModel: car.carModel,
                        vin: car.vin,
                        statusLabel: requestStatusLabel(car.status, strings),
                        requestStatus: car.status,
                        managerFullName: car.managerFullName,
                        external1cId: car.external1cId,
                        clientRating: car.clientRating,
                        clientRatingComment: car.clientRatingComment,
                        hasUnreadChat: unread.has(car.id),
                        hasStatusUpdate: attention.hasStatusUpdate(car.id),
                        statusUpdateSummary: attention.statusUpdateSummaryFor(
                          car.id,
                        ),
                        pendingActionHints: requestDetailUrgentActionHints(
                          car,
                          strings,
                        ),
                        isArchivedOffline: car.isArchivedOffline,
                        archivedByName: car.archivedByName,
                        statusSubType: car.statusSubType,
                        statusSubTypeLabel: requestStatusSubTypeLabel(
                          car.statusSubType,
                          strings,
                        ),
                      ),
                      onOpenDetails: () {
                        sl<RequestAttentionCubit>().clearStatusUpdated(car.id);
                        sl<RequestAttentionCubit>().clearDocsAction(car.id);
                        context.pushRequestDetail(car.id);
                      },
                      onOpenChat: () {
                        sl<RequestChatUnreadCubit>().clearUnread(car.id);
                        context.pushRequestChat(car.id);
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}
