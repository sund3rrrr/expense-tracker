-- Початкова схема та демо-дані (виконується лише при першому створенні volume)
CREATE TABLE IF NOT EXISTS expenses (
    id          SERIAL PRIMARY KEY,
    title       VARCHAR(120)  NOT NULL,
    amount      NUMERIC(10,2) NOT NULL CHECK (amount > 0),
    category    VARCHAR(30)   NOT NULL,
    spent_on    DATE          NOT NULL,
    created_at  TIMESTAMP     NOT NULL DEFAULT (now() AT TIME ZONE 'utc')
);

INSERT INTO expenses (title, amount, category, spent_on) VALUES
    ('Проїзний на місяць', 600.00, 'transport', CURRENT_DATE - 5),
    ('Продукти в АТБ',      845.50, 'food',      CURRENT_DATE - 2),
    ('Курс з Docker',       399.00, 'education', CURRENT_DATE - 1);
