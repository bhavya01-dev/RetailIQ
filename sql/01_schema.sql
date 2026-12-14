-- =============================================================================
-- RetailIQ: MySQL schema (design and reasons: docs/schema.md)
--
-- Re-runnable from scratch: it drops and recreates the whole database.
-- WARNING: running this deletes all loaded data. Reload with src/02_load_mysql.py.
--
-- Order of this file:
--   1. Database
--   2. Dimension tables (parents)
--   3. Fact tables (children, in dependency order)
--   4. Support table
--   5. Analysis indexes (separate, so EXPLAIN can be compared before and after)
--
-- Conventions: pk_ = primary key, fk_ = foreign key, uq_ = unique,
--              idx_ = index, chk_ = check constraint.
-- Every statement ends with a semicolon at the end of a line (src/db.py relies on this).
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 1. Database
-- -----------------------------------------------------------------------------
DROP DATABASE IF EXISTS retailiq;

CREATE DATABASE retailiq
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_0900_ai_ci;

USE retailiq;


-- -----------------------------------------------------------------------------
-- 2. Dimension tables
-- -----------------------------------------------------------------------------

-- One row per calendar day, 2016-01-01 to 2018-12-31. Built by the loader, not from a CSV.
CREATE TABLE dim_date (
    date_key        DATE        NOT NULL,
    year            SMALLINT    NOT NULL,
    quarter         TINYINT     NOT NULL,
    month           TINYINT     NOT NULL,
    month_name      VARCHAR(9)  NOT NULL,
    year_month_key  CHAR(7)     NOT NULL,   -- e.g. '2017-01' (year_month is a reserved word)
    day_of_month    TINYINT     NOT NULL,
    day_of_week     TINYINT     NOT NULL,   -- 1 = Monday ... 7 = Sunday (ISO)
    day_name        VARCHAR(9)  NOT NULL,
    is_weekend      TINYINT(1)  NOT NULL,
    CONSTRAINT pk_dim_date PRIMARY KEY (date_key),
    CONSTRAINT chk_date_quarter CHECK (quarter BETWEEN 1 AND 4),
    CONSTRAINT chk_date_month CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT chk_date_day_of_week CHECK (day_of_week BETWEEN 1 AND 7),
    CONSTRAINT chk_date_is_weekend CHECK (is_weekend IN (0, 1))
) ENGINE = InnoDB;

-- One row per customer_id. Olist creates a new customer_id for every order,
-- customer_unique_id is the real person.
CREATE TABLE dim_customer (
    customer_id               CHAR(32)     NOT NULL,
    customer_unique_id        CHAR(32)     NOT NULL,
    customer_zip_code_prefix  VARCHAR(5)   NOT NULL,   -- text, so leading zeros survive
    customer_city             VARCHAR(50)  NOT NULL,
    customer_state            CHAR(2)      NOT NULL,
    CONSTRAINT pk_dim_customer PRIMARY KEY (customer_id),
    CONSTRAINT chk_customer_zip CHECK (REGEXP_LIKE(customer_zip_code_prefix, '^[0-9]{5}$'))
) ENGINE = InnoDB;

-- One row per product. English category names were added during cleaning.
CREATE TABLE dim_product (
    product_id                     CHAR(32)     NOT NULL,
    product_category_name          VARCHAR(60)  NOT NULL,   -- 'unknown' if missing in source
    product_category_name_english  VARCHAR(60)  NOT NULL,
    product_name_length            SMALLINT     NULL,
    product_description_length     SMALLINT     NULL,
    product_photos_qty             SMALLINT     NULL,
    product_weight_g               INT          NULL,
    product_length_cm              SMALLINT     NULL,
    product_height_cm              SMALLINT     NULL,
    product_width_cm               SMALLINT     NULL,
    CONSTRAINT pk_dim_product PRIMARY KEY (product_id),
    -- Zero is allowed: 4 products weigh 0 g in the source (kept, rule 17)
    CONSTRAINT chk_product_measures_non_negative CHECK (
        product_name_length >= 0 AND product_description_length >= 0 AND product_photos_qty >= 0
        AND product_weight_g >= 0 AND product_length_cm >= 0
        AND product_height_cm >= 0 AND product_width_cm >= 0
    )
) ENGINE = InnoDB;

-- One row per seller.
CREATE TABLE dim_seller (
    seller_id               CHAR(32)     NOT NULL,
    seller_zip_code_prefix  VARCHAR(5)   NOT NULL,
    seller_city             VARCHAR(50)  NOT NULL,
    seller_state            CHAR(2)      NOT NULL,
    CONSTRAINT pk_dim_seller PRIMARY KEY (seller_id),
    CONSTRAINT chk_seller_zip CHECK (REGEXP_LIKE(seller_zip_code_prefix, '^[0-9]{5}$'))
) ENGINE = InnoDB;


-- -----------------------------------------------------------------------------
-- 3. Fact tables
-- -----------------------------------------------------------------------------

-- One row per order.
CREATE TABLE fact_order (
    order_id                        CHAR(32)     NOT NULL,
    customer_id                     CHAR(32)     NOT NULL,
    order_status                    VARCHAR(20)  NOT NULL,
    order_purchase_timestamp        DATETIME     NOT NULL,
    -- Computed by MySQL from the timestamp. The loader never writes it. Links to dim_date.
    order_purchase_date             DATE GENERATED ALWAYS AS (CAST(order_purchase_timestamp AS DATE)) STORED NOT NULL,
    order_approved_at               DATETIME     NULL,
    order_delivered_carrier_date    DATETIME     NULL,
    order_delivered_customer_date   DATETIME     NULL,   -- NULL for orders never delivered
    order_estimated_delivery_date   DATE         NOT NULL,
    is_delivered_without_date       TINYINT(1)   NOT NULL DEFAULT 0,
    is_canceled_with_delivery_date  TINYINT(1)   NOT NULL DEFAULT 0,
    is_date_inconsistent            TINYINT(1)   NOT NULL DEFAULT 0,
    has_no_items                    TINYINT(1)   NOT NULL DEFAULT 0,
    has_no_payment                  TINYINT(1)   NOT NULL DEFAULT 0,
    CONSTRAINT pk_fact_order PRIMARY KEY (order_id),
    -- Indexes that back the foreign keys (InnoDB requires them, named so EXPLAIN is readable)
    INDEX idx_order_customer (customer_id),
    INDEX idx_order_purchase_date (order_purchase_date),
    CONSTRAINT fk_order_customer FOREIGN KEY (customer_id)
        REFERENCES dim_customer (customer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_order_purchase_date FOREIGN KEY (order_purchase_date)
        REFERENCES dim_date (date_key) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT chk_order_status CHECK (order_status IN (
        'approved', 'canceled', 'created', 'delivered',
        'invoiced', 'processing', 'shipped', 'unavailable')),
    CONSTRAINT chk_order_flags CHECK (
        is_delivered_without_date IN (0, 1) AND is_canceled_with_delivery_date IN (0, 1)
        AND is_date_inconsistent IN (0, 1) AND has_no_items IN (0, 1) AND has_no_payment IN (0, 1))
) ENGINE = InnoDB;

-- One row per product line within an order. Source of product sales.
CREATE TABLE fact_order_item (
    order_id             CHAR(32)       NOT NULL,
    order_item_id        SMALLINT       NOT NULL,
    product_id           CHAR(32)       NOT NULL,
    seller_id            CHAR(32)       NOT NULL,
    shipping_limit_date  DATETIME       NOT NULL,
    price                DECIMAL(10,2)  NOT NULL,   -- exact money, never FLOAT
    freight_value        DECIMAL(10,2)  NOT NULL,
    CONSTRAINT pk_fact_order_item PRIMARY KEY (order_id, order_item_id),
    INDEX idx_item_product (product_id),
    INDEX idx_item_seller (seller_id),
    -- order_id needs no extra index: it is the first column of the primary key
    CONSTRAINT fk_item_order FOREIGN KEY (order_id)
        REFERENCES fact_order (order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_item_product FOREIGN KEY (product_id)
        REFERENCES dim_product (product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT fk_item_seller FOREIGN KEY (seller_id)
        REFERENCES dim_seller (seller_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT chk_item_line_number CHECK (order_item_id >= 1),
    CONSTRAINT chk_item_price CHECK (price >= 0),
    CONSTRAINT chk_item_freight CHECK (freight_value >= 0)
) ENGINE = InnoDB;

-- One row per payment record within an order.
CREATE TABLE fact_payment (
    order_id              CHAR(32)       NOT NULL,
    payment_sequential    SMALLINT       NOT NULL,
    payment_type          VARCHAR(20)    NOT NULL,
    payment_installments  SMALLINT       NOT NULL,
    payment_value         DECIMAL(10,2)  NOT NULL,
    is_zero_value         TINYINT(1)     NOT NULL DEFAULT 0,
    is_zero_installments  TINYINT(1)     NOT NULL DEFAULT 0,
    CONSTRAINT pk_fact_payment PRIMARY KEY (order_id, payment_sequential),
    CONSTRAINT fk_payment_order FOREIGN KEY (order_id)
        REFERENCES fact_order (order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT chk_payment_sequential CHECK (payment_sequential >= 1),
    CONSTRAINT chk_payment_type CHECK (payment_type IN (
        'boleto', 'credit_card', 'debit_card', 'not_defined', 'voucher')),
    -- >= 0, not >= 1: two real rows have 0 installments (flagged, kept)
    CONSTRAINT chk_payment_installments CHECK (payment_installments >= 0),
    CONSTRAINT chk_payment_value CHECK (payment_value >= 0),
    CONSTRAINT chk_payment_flags CHECK (is_zero_value IN (0, 1) AND is_zero_installments IN (0, 1))
) ENGINE = InnoDB;

-- One row per review record. review_id is NOT unique in the source (reused across
-- orders), so a surrogate key is the primary key and (review_id, order_id) is unique.
CREATE TABLE fact_review (
    review_key               INT          NOT NULL AUTO_INCREMENT,
    review_id                CHAR(32)     NOT NULL,
    order_id                 CHAR(32)     NOT NULL,
    review_score             TINYINT      NOT NULL,
    review_creation_date     DATETIME     NOT NULL,   -- not DATE: 85 rows carry a time
    review_answer_timestamp  DATETIME     NOT NULL,
    is_shared_review_id      TINYINT(1)   NOT NULL DEFAULT 0,
    CONSTRAINT pk_fact_review PRIMARY KEY (review_key),
    CONSTRAINT uq_review_id_order UNIQUE (review_id, order_id),
    INDEX idx_review_order (order_id),
    CONSTRAINT fk_review_order FOREIGN KEY (order_id)
        REFERENCES fact_order (order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    CONSTRAINT chk_review_score CHECK (review_score BETWEEN 1 AND 5),
    CONSTRAINT chk_review_flag CHECK (is_shared_review_id IN (0, 1))
) ENGINE = InnoDB;


-- -----------------------------------------------------------------------------
-- 4. Support table: audit trail of the cleaning step (data/processed/etl_quality_log.csv)
-- -----------------------------------------------------------------------------
CREATE TABLE etl_quality_log (
    log_id        INT           NOT NULL AUTO_INCREMENT,
    file_name     VARCHAR(40)   NOT NULL,   -- CSV column 'file' (a MySQL keyword)
    step_name     VARCHAR(60)   NOT NULL,   -- CSV column 'step'
    rows_before   INT           NOT NULL,
    rows_after    INT           NOT NULL,
    rows_dropped  INT           NOT NULL,
    rows_flagged  INT           NOT NULL,
    note          VARCHAR(255)  NULL,
    CONSTRAINT pk_etl_quality_log PRIMARY KEY (log_id),
    CONSTRAINT uq_log_file_step UNIQUE (file_name, step_name),
    CONSTRAINT chk_log_row_math CHECK (rows_after = rows_before - rows_dropped)
) ENGINE = InnoDB;


-- =============================================================================
-- 5. ANALYSIS INDEXES
-- These only speed up expected queries. No key depends on them. To demonstrate
-- their effect, DROP one, run EXPLAIN on a query, re-create it and run EXPLAIN again.
-- =============================================================================

-- Date-range filters and monthly sales trends
CREATE INDEX idx_order_purchase_ts ON fact_order (order_purchase_timestamp);

-- "Delivered orders in a period": status alone has only 8 values, so pair it with the date
CREATE INDEX idx_order_status_purchase ON fact_order (order_status, order_purchase_timestamp);

-- Repeat customers, RFM and cohorts group by the real person
CREATE INDEX idx_customer_unique ON dim_customer (customer_unique_id);

-- Sales and delivery by state
CREATE INDEX idx_customer_state ON dim_customer (customer_state);
CREATE INDEX idx_seller_state ON dim_seller (seller_state);

-- Category rankings and filters
CREATE INDEX idx_product_category_en ON dim_product (product_category_name_english);
