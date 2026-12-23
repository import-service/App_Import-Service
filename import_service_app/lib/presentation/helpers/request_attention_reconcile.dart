import 'package:import_service_app/core/auth/auth_session_controller.dart';
import 'package:import_service_app/core/auth/session_role.dart';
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
///
/// Сверка двусторонняя: если push не дошёл/не обработался, а по файлам заявки
/// видно, что клиент ждёт подписи или чека — флаг выставляем. Только для
/// клиентской сессии: менеджерам красный «подпишите» не действие, а шум.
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
  final session = sl<AuthSessionController>();
  if (isCatalogStaffSession(session)) return;
  for (final item in items) {
    if (attention.state.docsActionIds.contains(item.id)) continue;
    if (hasPendingClientUploadActions(item)) {
      attention.markDocsAction(item.id);
    }
  }
}
