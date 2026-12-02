-- Текстовое поле «марка/модель ранее ввезённых авто» (заменяет выбор дат, опционально).
ALTER TABLE customs_requests
  ADD COLUMN previous_import_note VARCHAR(500) NULL DEFAULT NULL
    COMMENT 'Марка/модель ранее ввезённых авто, свободный текст из МП'
    AFTER previous_import_dates;
