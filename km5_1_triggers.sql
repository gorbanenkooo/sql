DROP TABLE IF EXISTS spec_counters CASCADE;
DROP TABLE IF EXISTS rental_items CASCADE;
DROP FUNCTION IF EXISTS get_next_val(TEXT, TEXT) CASCADE;
DROP FUNCTION IF EXISTS sync_spec_max() CASCADE;

CREATE TABLE spec_counters (
    id SERIAL PRIMARY KEY,
    table_name TEXT NOT NULL,
    column_name TEXT NOT NULL,
    current_max INTEGER NOT NULL DEFAULT 0,
    CONSTRAINT uq_spec_table_col UNIQUE (table_name, column_name)
);

INSERT INTO spec_counters (table_name, column_name, current_max)
VALUES ('spec_counters', 'id', 1);

CREATE TABLE rental_items (
    item_code INTEGER PRIMARY KEY,
    deposit_amount INTEGER NOT NULL
);

CREATE OR REPLACE FUNCTION sync_spec_max()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_table_name TEXT := TG_ARGV[0];
    v_col_name   TEXT := TG_ARGV[1];
    v_new_val    INTEGER;
    v_sql        TEXT;
BEGIN
    v_sql := format('SELECT ($1).%I::INTEGER', v_col_name);
    EXECUTE v_sql INTO v_new_val USING NEW;

    IF v_new_val IS NOT NULL THEN
        UPDATE spec_counters
        SET current_max = v_new_val
        WHERE table_name = v_table_name
          AND column_name = v_col_name
          AND v_new_val > current_max;
    END IF;

    RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION get_next_val(p_table TEXT, p_column TEXT)
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_max_val      INTEGER;
    v_next_val     INTEGER;
    v_spec_id      INTEGER;
    v_trigger_name TEXT;
BEGIN
    SELECT current_max
    INTO v_max_val
    FROM spec_counters
    WHERE table_name = p_table AND column_name = p_column;

    IF FOUND THEN
        v_next_val := v_max_val + 1;
        UPDATE spec_counters
        SET current_max = v_next_val
        WHERE table_name = p_table AND column_name = p_column;
        RETURN v_next_val;
    END IF;

    EXECUTE format('SELECT COALESCE(MAX(%I), 0) FROM %I', p_column, p_table)
    INTO v_max_val;

    v_next_val := v_max_val + 1;
    v_spec_id := get_next_val('spec_counters', 'id');

    INSERT INTO spec_counters (id, table_name, column_name, current_max)
    VALUES (v_spec_id, p_table, p_column, v_next_val);

    v_trigger_name := format('trg_sync_%s_%s', p_table, p_column);

    IF NOT EXISTS (
        SELECT 1
        FROM pg_trigger
        WHERE tgname = v_trigger_name
          AND tgrelid = p_table::regclass
    ) THEN
        EXECUTE format(
            'CREATE TRIGGER %I AFTER INSERT OR UPDATE OF %I ON %I FOR EACH ROW EXECUTE FUNCTION sync_spec_max(%L, %L)',
            v_trigger_name, p_column, p_table, p_table, p_column
        );
    END IF;

    RETURN v_next_val;
END;
$$;

-- Тест 1: первичное обращение к паре ('rental_items', 'item_code') создаёт запись и триггер
SELECT get_next_val('rental_items', 'item_code');

-- Тест 2: вставка в обход ХП со значением 50 обновляет current_max до 50
INSERT INTO rental_items (item_code, deposit_amount) VALUES (50, 1500);

-- Тест 3: вставка меньшего значения 25 НЕ уменьшает current_max
INSERT INTO rental_items (item_code, deposit_amount) VALUES (25, 800);

-- Тест 4: UPDATE со значением 75 поднимает current_max до 75
UPDATE rental_items SET item_code = 75 WHERE item_code = 25;

SELECT * FROM spec_counters ORDER BY id;