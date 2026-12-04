-- DDL only (no data), extracted from the cafe database
CREATE TABLE admin_expenses (
        id TEXT PRIMARY KEY,
        amount REAL,
        description TEXT,
        date TEXT,
        shift_id TEXT,
        month TEXT,
        year TEXT
    , business_date TEXT, source_type TEXT DEFAULT NULL, source_ref_id TEXT DEFAULT NULL);
CREATE TABLE admin_received_days (
                    business_date TEXT PRIMARY KEY,
                    received INTEGER NOT NULL DEFAULT 0,
                    received_at TEXT,
                    received_by TEXT
                );
CREATE TABLE categories (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL
        );
CREATE TABLE `customers` (`id` TEXT, `customer_name` TEXT, `phone` TEXT, `created_at` TEXT, PRIMARY KEY (`id`));
CREATE TABLE "daily_consumption" (
	"id"	INTEGER,
	"date"	TEXT,
	"material"	TEXT,
	"total"	REAL,
	"month"	INTEGER,
	"year"	INTEGER
);
CREATE TABLE daily_expenses_summary (
    business_date TEXT PRIMARY KEY,
    total_expenses REAL NOT NULL DEFAULT 0,
    expenses_count INTEGER NOT NULL DEFAULT 0,
    updated_at DATETIME
);
CREATE TABLE daily_salaries_summary (
    business_date TEXT PRIMARY KEY,
    total_salaries REAL NOT NULL DEFAULT 0,
    salaries_count INTEGER NOT NULL DEFAULT 0,
    top_employee_name TEXT,
    top_employee_paid REAL NOT NULL DEFAULT 0,
    updated_at DATETIME
);
CREATE TABLE daily_sales_summary (
    business_date TEXT PRIMARY KEY,
    total_sales REAL NOT NULL DEFAULT 0,
    sales_count INTEGER NOT NULL DEFAULT 0,
    top_product_name TEXT,
    top_product_qty REAL NOT NULL DEFAULT 0,
    updated_at DATETIME
);
CREATE TABLE employee_consumption (
        id TEXT PRIMARY KEY,
        employee_name TEXT,
        item_name TEXT,
        quantity INTEGER,
        date TEXT,
        time TEXT,
        consumed_by TEXT,
        shift_id TEXT,
        month TEXT,
        year TEXT
    , business_date TEXT);
CREATE TABLE employee_consumption_limits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        item_name TEXT UNIQUE NOT NULL,
        limit_value INTEGER NOT NULL DEFAULT 999,
        updated_at TEXT NOT NULL,
        updated_by TEXT NOT NULL
    );
CREATE TABLE expenses (
        id TEXT PRIMARY KEY,
        shift_id TEXT,
        description TEXT,
        amount REAL,
        time TEXT,
        business_date TEXT,
        cashier TEXT,
        month TEXT,
        year TEXT
    );
CREATE TABLE inventory (
        id TEXT PRIMARY KEY,
        name TEXT,
        stock REAL,
        unit TEXT,
        min_stock REAL
    , avg_cost REAL NOT NULL DEFAULT 0, supplier_id TEXT);
CREATE TABLE inventory_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            item_name TEXT NOT NULL,
            old_stock REAL NOT NULL,
            new_stock REAL NOT NULL,
            difference REAL NOT NULL,
            action VARCHAR(50) DEFAULT 'adjustment',
            user_id INTEGER,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP
        );
CREATE TABLE invoice_edit_log (
        id TEXT PRIMARY KEY,
        invoice_id TEXT NOT NULL,
        action TEXT NOT NULL,
        description TEXT NOT NULL,
        done_by TEXT NOT NULL,
        done_at TEXT NOT NULL
    );
CREATE TABLE items (
        id TEXT PRIMARY KEY,
        name TEXT,
        price REAL,
        raw_materials TEXT,
        is_fast INTEGER DEFAULT 0,
        can_always_delete INTEGER DEFAULT 0
    , sort_order INTEGER NOT NULL DEFAULT 0, fast_button_order INTEGER DEFAULT 0);
CREATE TABLE kitchen_batches (
                batch_uuid TEXT PRIMARY KEY,
                table_id TEXT NOT NULL,
                table_name TEXT DEFAULT '',
                customer_name TEXT DEFAULT '',
                status TEXT DEFAULT 'pending',
                due_at DATETIME,
                trigger_mode TEXT DEFAULT 'auto',
                message_chat_id TEXT DEFAULT '',
                message_id TEXT DEFAULT '',
                telegram_response TEXT DEFAULT '',
                error TEXT DEFAULT '',
                dispatch_attempts INTEGER DEFAULT 0,
                last_dispatch_attempt_at DATETIME,
                sent_at DATETIME,
                prepared_at DATETIME,
                confirmed_by TEXT DEFAULT '',
                created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
                updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
            );
CREATE TABLE kitchen_order_states (
                order_id TEXT PRIMARY KEY,
                table_id TEXT NOT NULL,
                batch_uuid TEXT NOT NULL,
                pending INTEGER DEFAULT 1,
                sent INTEGER DEFAULT 0,
                prepared INTEGER DEFAULT 0,
                sent_at DATETIME,
                prepared_at DATETIME,
                created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
                updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
            , item_name TEXT DEFAULT '', quantity INTEGER DEFAULT 1, order_time DATETIME, cancelled INTEGER DEFAULT 0, cancelled_at DATETIME);
CREATE TABLE order_cancellations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id INTEGER,
            reason TEXT,
            cancelled_by INTEGER,
            cancelled_at DATETIME
        );
CREATE TABLE order_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id VARCHAR(50),
            product_id INTEGER,
            product_name TEXT,
            quantity INTEGER DEFAULT 1,
            price REAL DEFAULT 0,
            notes TEXT,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP
        );
CREATE TABLE orders (
        id TEXT PRIMARY KEY,
        table_id TEXT,
        item_name TEXT,
        price REAL,
        quantity INTEGER,
        order_time TEXT
    , shift_id VARCHAR(50) DEFAULT NULL, customer_name TEXT DEFAULT NULL, month INTEGER DEFAULT NULL, year INTEGER DEFAULT NULL, business_date DATE DEFAULT NULL, status VARCHAR(20) DEFAULT 'pending', payment_status VARCHAR(20) DEFAULT 'pending', total_amount REAL DEFAULT 0, created_at DATETIME);
CREATE TABLE payments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            order_id VARCHAR(50) NOT NULL,
            amount REAL NOT NULL DEFAULT 0,
            payment_method VARCHAR(20) DEFAULT 'cash',
            reference TEXT,
            notes TEXT,
            business_date DATE,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP
        );
CREATE TABLE "purchase_order_items" (
                        id TEXT PRIMARY KEY,
                        order_id TEXT NOT NULL,
                        inventory_id TEXT,
                        item_name TEXT NOT NULL,
                        qty REAL NOT NULL DEFAULT 0,
                        unit TEXT,
                        unit_price REAL NOT NULL DEFAULT 0,
                        total_price REAL NOT NULL DEFAULT 0,
                        created_at DATETIME
                    );
CREATE TABLE "purchase_orders" (
                        id TEXT PRIMARY KEY,
                        supplier_id TEXT NOT NULL,
                        order_date DATETIME NOT NULL,
                        status TEXT NOT NULL DEFAULT 'draft',
                        notes TEXT,
                        business_date DATE,
                        created_by TEXT,
                        converted_invoice_id TEXT,
                        converted_at DATETIME,
                        created_at DATETIME
                    );
CREATE TABLE purchase_return_items (
                id TEXT PRIMARY KEY,
                return_id TEXT NOT NULL,
                invoice_id TEXT,
                inventory_id TEXT NOT NULL,
                item_name TEXT NOT NULL,
                qty REAL NOT NULL DEFAULT 0,
                unit TEXT,
                unit_price REAL NOT NULL DEFAULT 0,
                total_price REAL NOT NULL DEFAULT 0,
                created_at DATETIME
            );
CREATE TABLE purchase_returns (
                id TEXT PRIMARY KEY,
                invoice_id TEXT,
                supplier_id TEXT NOT NULL,
                return_date DATE NOT NULL,
                return_type TEXT NOT NULL DEFAULT 'manual',
                total_amount REAL NOT NULL DEFAULT 0,
                notes TEXT,
                created_by TEXT,
                created_at DATETIME
            );
CREATE TABLE purchases (
            id TEXT PRIMARY KEY,
            supplier_id TEXT NOT NULL,
            purchase_date DATETIME NOT NULL,
            total_amount REAL NOT NULL DEFAULT 0,
            paid_amount REAL NOT NULL DEFAULT 0,
            image_path TEXT,
            notes TEXT,
            business_date DATE,
            created_at DATETIME,
            FOREIGN KEY (supplier_id) REFERENCES suppliers(id)
        );
CREATE TABLE raw_material_transactions (
        id TEXT PRIMARY KEY,
        material TEXT,
        quantity REAL,
        date TEXT,
        notes TEXT,
        shift_id TEXT,
        month TEXT,
        year TEXT
    , supplier_id TEXT DEFAULT '', invoice_id TEXT DEFAULT '', supplier_name TEXT DEFAULT '', unit_price REAL DEFAULT 0, transaction_type TEXT DEFAULT 'manual');
CREATE TABLE rental_tables (
        id TEXT PRIMARY KEY,
        table_id TEXT,
        rental_type TEXT,
        start_time TEXT,
        status TEXT,
        price REAL,
        shift_id TEXT,
        end_time TEXT,
        month TEXT,
        year TEXT
    );
CREATE TABLE salaries (
        id TEXT PRIMARY KEY,
        employee_id TEXT,
        employee_name TEXT,
        amount REAL DEFAULT 0,
        paid_amount REAL DEFAULT 0,
        date TEXT,
        paid_by TEXT,
        notes TEXT,
        status TEXT,
        shift_id TEXT,
        month TEXT,
        year TEXT,
        business_date TEXT,
        time TEXT
    );
CREATE TABLE salary_employees (
        id TEXT PRIMARY KEY,
        employee_name TEXT,
        daily_salary REAL,
        notes TEXT,
        created_at TEXT
    );
CREATE TABLE sales (
        id TEXT PRIMARY KEY,
        table_id TEXT,
        item_name TEXT,
        price REAL,
        quantity INTEGER,
        order_time TEXT,
        close_time TEXT,
        shift_id TEXT,
        customer_name TEXT,
        month TEXT,
        year TEXT
    , business_date TEXT, payment_method VARCHAR(20) DEFAULT 'cash', cashier_name VARCHAR(100) DEFAULT NULL, counted_in_shift BOOLEAN DEFAULT 0, is_carried_forward BOOLEAN DEFAULT 0);
CREATE TABLE sales_returns (
                id TEXT PRIMARY KEY,
                sale_id TEXT NOT NULL,
                table_id TEXT,
                table_name TEXT,
                item_name TEXT NOT NULL,
                customer_name TEXT,
                cashier_name TEXT,
                returned_by TEXT,
                payment_method TEXT,
                unit_price REAL NOT NULL DEFAULT 0,
                returned_quantity INTEGER NOT NULL DEFAULT 0,
                returned_total REAL NOT NULL DEFAULT 0,
                reason TEXT,
                shift_id TEXT,
                business_date TEXT,
                returned_at TEXT NOT NULL,
                created_at TEXT NOT NULL
            );
CREATE TABLE settings (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            `key` VARCHAR(100) UNIQUE,
            value TEXT,
            created_at DATETIME,
            updated_at DATETIME
        );
CREATE TABLE shift_resets (
            reset_id TEXT PRIMARY KEY,
            shift_id TEXT,
            cashier_id INTEGER,
            reset_time DATETIME,
            reset_notes TEXT,
            FOREIGN KEY (shift_id) REFERENCES shifts(shift_id)
        );
CREATE TABLE "shifts" (
	"shift_id"	TEXT,
	"cashier_name"	TEXT,
	"start_time"	TEXT,
	"end_time"	TEXT,
	"end_cash_expected"	REAL,
	"status"	TEXT,
	"start_cash"	REAL,
	"shift_type"	TEXT,
	"business_date"	TEXT, cashier_id INTEGER,
	PRIMARY KEY("shift_id")
);
CREATE TABLE supplier_invoices (
        id TEXT PRIMARY KEY, supplier_id TEXT NOT NULL,
        invoice_date TEXT NOT NULL, total_amount REAL NOT NULL DEFAULT 0,
        paid_amount REAL NOT NULL DEFAULT 0, items_json TEXT,
        image_path TEXT, notes TEXT, created_at TEXT NOT NULL,
        FOREIGN KEY (supplier_id) REFERENCES suppliers(id)
    );
CREATE TABLE "supplier_payments" (
	"id"	,
	"invoice_id"	,
	"supplier_id"	,
	"amount"	,
	"paid_by"	,
	"paid_at"	,
	"notes"	
);
CREATE TABLE "suppliers" (
	"id"	,
	"name"	,
	"phone"	,
	"address"	,
	"notes"	,
	"created_at"	
);
CREATE TABLE tables (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name VARCHAR(100) NOT NULL,
            type VARCHAR(20) DEFAULT 'regular',
            section VARCHAR(50) DEFAULT 'main',
            capacity INTEGER DEFAULT 4,
            status VARCHAR(20) DEFAULT 'available',
            customer_name TEXT,
            created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
            updated_at DATETIME
        );
CREATE TABLE "tables_config" (
	"id"	TEXT,
	"name"	TEXT,
	"type"	TEXT,
	"status"	TEXT,
	"customer_name"	TEXT,
	"sort_order"	
, section TEXT DEFAULT 'main', capacity INTEGER DEFAULT 4, is_active INTEGER DEFAULT 1);
CREATE TABLE units (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                symbol TEXT
            );
CREATE TABLE users (
        id TEXT PRIMARY KEY,
        username TEXT UNIQUE,
        display_name TEXT,
        password TEXT,
        role TEXT,
        permissions TEXT,
        created_at TEXT
    , status TEXT DEFAULT 'active', telegram_user_id TEXT DEFAULT '', telegram_username TEXT DEFAULT '', telegram_linked_at TEXT);
CREATE INDEX idx_daily_expenses_summary_total_expenses
ON daily_expenses_summary (total_expenses DESC);
CREATE INDEX idx_daily_salaries_summary_total
ON daily_salaries_summary (total_salaries DESC);
CREATE INDEX idx_daily_sales_summary_total_sales
ON daily_sales_summary (total_sales DESC);
CREATE INDEX idx_expenses_business_date_time
ON expenses (business_date, time);
CREATE INDEX idx_expenses_cashier
ON expenses (cashier);
CREATE INDEX idx_expenses_month_year
ON expenses (month, year);
CREATE INDEX idx_kitchen_batches_due ON kitchen_batches(status, due_at);
CREATE INDEX idx_kitchen_batches_table_status ON kitchen_batches(table_id, status);
CREATE INDEX idx_kitchen_order_states_batch ON kitchen_order_states(batch_uuid);
CREATE INDEX idx_kitchen_order_states_table ON kitchen_order_states(table_id);
CREATE INDEX idx_orders_table_id
ON orders(table_id, id);
CREATE INDEX idx_orders_table_time
ON orders(table_id, order_time);
CREATE INDEX idx_rental_tables_status_start
ON rental_tables(status, start_time DESC);
CREATE INDEX idx_rental_tables_table_status_start
ON rental_tables(table_id, status, start_time DESC);
CREATE INDEX idx_salaries_business_date_date
ON salaries (business_date, date);
CREATE INDEX idx_salaries_employee_paid_by
ON salaries (employee_name, paid_by);
CREATE INDEX idx_salaries_month_year
ON salaries (month, year);
CREATE INDEX idx_sales_business_date ON sales(business_date);
CREATE INDEX idx_sales_business_date_close_time
ON sales (business_date, close_time);
CREATE INDEX idx_sales_carried ON sales(is_carried_forward);
CREATE INDEX idx_sales_close_time
ON sales(close_time);
CREATE INDEX idx_sales_counted ON sales(counted_in_shift);
CREATE INDEX idx_sales_month_year
ON sales (month, year);
CREATE INDEX idx_sales_returns_business_date ON sales_returns(business_date, returned_at DESC);
CREATE INDEX idx_sales_returns_sale_id ON sales_returns(sale_id);
CREATE INDEX idx_sales_shift ON sales(shift_id);
CREATE INDEX idx_sales_shift_id
ON sales (shift_id);
CREATE INDEX idx_sales_table_item_customer
ON sales (table_id, item_name, customer_name);
CREATE INDEX idx_shifts_business_date
ON shifts(business_date);
CREATE INDEX idx_shifts_shift_id
ON shifts(shift_id);
CREATE UNIQUE INDEX idx_suppliers_id_unique ON suppliers(id);
CREATE UNIQUE INDEX idx_users_telegram_user_id_unique
            ON users(telegram_user_id)
            WHERE telegram_user_id IS NOT NULL AND telegram_user_id <> '';
