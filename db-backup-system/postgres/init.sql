CREATE TABLE IF NOT EXISTS students (
    id SERIAL PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    grade INT CHECK (grade BETWEEN 0 AND 100),
    created_at TIMESTAMP DEFAULT NOW()
);

INSERT INTO students (name, grade) VALUES
('Іваненко Іван', 90),
('Петренко Петро', 85),
('Шевченко Тарас', 95),
('Коваленко Олена', 78);