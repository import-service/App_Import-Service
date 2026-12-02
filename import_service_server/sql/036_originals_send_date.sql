-- Плановая дата направления оригиналов (ставит менеджер в 1С, опционально).
ALTER TABLE customs_requests
  ADD COLUMN originals_send_date DATE NULL DEFAULT NULL
    COMMENT 'Дата направления оригиналов из 1С (state.originalsSendDate), NULL — не задана'
    AFTER owned_vehicles;
