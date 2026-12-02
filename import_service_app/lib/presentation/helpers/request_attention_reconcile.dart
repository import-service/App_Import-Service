import 'package:import_service_app/core/di/injection_container.dart';
import 'package:import_service_app/presentation/bloc/car_inventory/car_inventory_cubit.dart';
import 'package:import_service_app/presentation/bloc/request_attention/request_attention_cubit.dart';
import 'package:import_service_app/presentation/helpers/request_detail_pending_actions.dart';

/// Единая сверка алармов с фактическими данными заявок.
///
/// Push-driven флаги `docsAction` могут зависнуть (push пришёл, клиент всё
/// загрузил, но в деталку не заходил — флаг не сбрасывался). Здесь снимаем
/// флаги, которые не подтверждаются вычисленным состоянием файлов заявки.
/// Вызывать после любого обновления инвентаря (refresh списка, push, upload).
void reconcileRequestAttentionWithInventory() {
  final attention = sl<RequestAttentionCubit>();
  final items = sl<CarInventoryCubit>().state.items;
  for (final id in attention.state.docsActionIds.toList()) {
    final item = items.where((e) => e.id == id).firstOrNull;
    if (item == null) continue;
    if (!hasPendingClientUploadActions(item)) {
      attention.clearDocsAction(id);
    }
  }
}
