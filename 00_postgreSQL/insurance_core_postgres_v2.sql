-- =====================================================================
-- INSURANCE_CORE  -  AUTO INSURANCE CORE SYSTEM (PostgreSQL 14+)
-- Source system: policy administration + claims management (siniestros)
-- Purpose: practice hard SQL, dashboards, and feed a Snowflake medallion
--          architecture (bronze/silver/gold) for RISK and FRAUD detection.
--
-- v2: adds section 16 (Cortex AI layer): free-text tables, new columns,
--     knowledge base and an answer key for AI_CLASSIFY / sentiment / agents.
-- Run:   psql -v ON_ERROR_STOP=1 -d <your_db> -f insurance_core_postgres_v2.sql
-- Data is reproducible (setseed). Dates are relative to CURRENT_DATE.
--
-- Fraud / risk patterns are embedded in the generated data (see section 9).
-- Nothing in the claim table labels them: the only labels are the outcomes
-- in fraud_investigation (a subset of claims), like in real life.
-- =====================================================================

DROP SCHEMA IF EXISTS insurance_core CASCADE;
CREATE SCHEMA insurance_core;
COMMENT ON SCHEMA insurance_core IS
  'Core auto-insurance system: customers, vehicles, policies, billing, claims, repairs, reinsurance, fraud investigations';
SET search_path TO insurance_core, public;
SET client_encoding TO 'UTF8';

-- =====================================================================
-- 1. GEOGRAPHY
-- =====================================================================
CREATE TABLE department (
    department_id  SERIAL PRIMARY KEY,
    name           VARCHAR(60) NOT NULL UNIQUE
);

CREATE TABLE city (
    city_id        SERIAL PRIMARY KEY,
    department_id  INT NOT NULL REFERENCES department(department_id),
    name           VARCHAR(60) NOT NULL,
    risk_zone      SMALLINT NOT NULL CHECK (risk_zone BETWEEN 1 AND 5),   -- 5 = riskiest
    UNIQUE (department_id, name)
);

CREATE TABLE address (
    address_id    SERIAL PRIMARY KEY,
    city_id       INT NOT NULL REFERENCES city(city_id),
    street        VARCHAR(120) NOT NULL,
    neighborhood  VARCHAR(80)
);

-- =====================================================================
-- 2. PARTIES: CUSTOMERS, DRIVERS, AGENTS, BRANCHES
-- =====================================================================
CREATE TABLE customer_segment (
    segment_id  SERIAL PRIMARY KEY,
    name        VARCHAR(40) NOT NULL UNIQUE
);

CREATE TABLE customer (
    customer_id              SERIAL PRIMARY KEY,
    document_type            VARCHAR(5)  NOT NULL DEFAULT 'CC',
    document_number          VARCHAR(20) NOT NULL UNIQUE,
    first_name               VARCHAR(60) NOT NULL,
    last_name                VARCHAR(60) NOT NULL,
    birth_date               DATE NOT NULL,
    gender                   CHAR(1) CHECK (gender IN ('F','M')),
    email                    VARCHAR(120),
    phone                    VARCHAR(20),
    segment_id               INT REFERENCES customer_segment(segment_id),
    referred_by_customer_id  INT REFERENCES customer(customer_id),         -- self reference
    is_active                BOOLEAN NOT NULL DEFAULT TRUE,
    created_at               TIMESTAMP NOT NULL DEFAULT now(),
    updated_at               TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE customer_address (
    customer_address_id  SERIAL PRIMARY KEY,
    customer_id          INT NOT NULL REFERENCES customer(customer_id),
    address_id           INT NOT NULL REFERENCES address(address_id),
    address_type         VARCHAR(10) NOT NULL CHECK (address_type IN ('HOME','WORK','BILLING')),
    is_primary           BOOLEAN NOT NULL DEFAULT FALSE,
    valid_from           DATE NOT NULL,
    valid_to             DATE,
    UNIQUE (customer_id, address_type, valid_from)
);

CREATE TABLE branch (
    branch_id    SERIAL PRIMARY KEY,
    name         VARCHAR(60) NOT NULL UNIQUE,
    city_id      INT NOT NULL REFERENCES city(city_id),
    opened_date  DATE NOT NULL
);

CREATE TABLE agent (
    agent_id         SERIAL PRIMARY KEY,
    branch_id        INT NOT NULL REFERENCES branch(branch_id),
    manager_id       INT REFERENCES agent(agent_id),                       -- hierarchy
    full_name        VARCHAR(100) NOT NULL,
    hire_date        DATE NOT NULL,
    commission_rate  NUMERIC(5,4) NOT NULL,
    is_active        BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE driver (
    driver_id            SERIAL PRIMARY KEY,
    customer_id          INT REFERENCES customer(customer_id),             -- NULL = driver who is not a customer
    document_number      VARCHAR(20) NOT NULL UNIQUE,
    first_name           VARCHAR(60) NOT NULL,
    last_name            VARCHAR(60) NOT NULL,
    birth_date           DATE NOT NULL,
    license_number       VARCHAR(20) NOT NULL UNIQUE,
    license_category     VARCHAR(3)  NOT NULL,
    license_issued_date  DATE NOT NULL
);

CREATE TABLE violation_type (
    violation_type_id  SERIAL PRIMARY KEY,
    code               VARCHAR(20) NOT NULL UNIQUE,
    description        VARCHAR(100) NOT NULL,
    severity_points    SMALLINT NOT NULL
);

CREATE TABLE traffic_violation (
    violation_id       SERIAL PRIMARY KEY,
    driver_id          INT NOT NULL REFERENCES driver(driver_id),
    violation_type_id  INT NOT NULL REFERENCES violation_type(violation_type_id),
    violation_date     DATE NOT NULL,
    fine_amount        NUMERIC(12,2) NOT NULL,
    city_id            INT NOT NULL REFERENCES city(city_id)
);

-- =====================================================================
-- 3. VEHICLES
-- =====================================================================
CREATE TABLE vehicle_brand (
    brand_id  SERIAL PRIMARY KEY,
    name      VARCHAR(50) NOT NULL UNIQUE
);

CREATE TABLE vehicle_category (
    category_id  SERIAL PRIMARY KEY,
    name         VARCHAR(30) NOT NULL UNIQUE,
    risk_factor  NUMERIC(4,2) NOT NULL
);

CREATE TABLE vehicle_model (
    model_id     SERIAL PRIMARY KEY,
    brand_id     INT NOT NULL REFERENCES vehicle_brand(brand_id),
    category_id  INT NOT NULL REFERENCES vehicle_category(category_id),
    name         VARCHAR(60) NOT NULL,
    fuel_type    VARCHAR(10) NOT NULL CHECK (fuel_type IN ('GASOLINE','DIESEL','HYBRID','ELECTRIC')),
    list_price   NUMERIC(14,2) NOT NULL,                                    -- new price, COP
    UNIQUE (brand_id, name)
);

CREATE TABLE vehicle (
    vehicle_id          SERIAL PRIMARY KEY,
    model_id            INT NOT NULL REFERENCES vehicle_model(model_id),
    plate               VARCHAR(10) NOT NULL UNIQUE,
    vin                 VARCHAR(20) NOT NULL UNIQUE,
    model_year          INT NOT NULL CHECK (model_year BETWEEN 1990 AND 2100),
    color               VARCHAR(20),
    registered_city_id  INT NOT NULL REFERENCES city(city_id),
    created_at          TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE vehicle_ownership (
    ownership_id  SERIAL PRIMARY KEY,
    vehicle_id    INT NOT NULL REFERENCES vehicle(vehicle_id),
    customer_id   INT NOT NULL REFERENCES customer(customer_id),
    owned_from    DATE NOT NULL,
    owned_to      DATE,                                                      -- NULL = current owner
    CHECK (owned_to IS NULL OR owned_to > owned_from)
);

CREATE TABLE vehicle_valuation (
    valuation_id    SERIAL PRIMARY KEY,
    vehicle_id      INT NOT NULL REFERENCES vehicle(vehicle_id),
    valuation_date  DATE NOT NULL,
    market_value    NUMERIC(14,2) NOT NULL,
    UNIQUE (vehicle_id, valuation_date)
);

-- =====================================================================
-- 4. PRODUCTS, COVERAGES, TARIFFS
-- =====================================================================
CREATE TABLE product (
    product_id  SERIAL PRIMARY KEY,
    name        VARCHAR(40) NOT NULL UNIQUE,
    base_rate   NUMERIC(6,4) NOT NULL,
    is_active   BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE coverage (
    coverage_id   SERIAL PRIMARY KEY,
    name          VARCHAR(60) NOT NULL UNIQUE,
    description   VARCHAR(200),
    is_mandatory  BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE TABLE product_coverage (
    product_id   INT NOT NULL REFERENCES product(product_id),
    coverage_id  INT NOT NULL REFERENCES coverage(coverage_id),
    rate_weight  NUMERIC(5,2) NOT NULL,
    PRIMARY KEY (product_id, coverage_id)
);

CREATE TABLE tariff (
    product_id   INT NOT NULL REFERENCES product(product_id),
    category_id  INT NOT NULL REFERENCES vehicle_category(category_id),
    risk_zone    SMALLINT NOT NULL CHECK (risk_zone BETWEEN 1 AND 5),
    annual_rate  NUMERIC(7,5) NOT NULL,                                      -- % of agreed value
    PRIMARY KEY (product_id, category_id, risk_zone)
);

CREATE TABLE discount (
    discount_id   SERIAL PRIMARY KEY,
    name          VARCHAR(50) NOT NULL UNIQUE,
    discount_pct  NUMERIC(4,3) NOT NULL
);

-- =====================================================================
-- 5. POLICIES
-- =====================================================================
CREATE TABLE policy_status (
    status_id  SERIAL PRIMARY KEY,
    code       VARCHAR(15) NOT NULL UNIQUE
);

CREATE TABLE sales_channel (
    channel_id  SERIAL PRIMARY KEY,
    name        VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE policy (
    policy_id               SERIAL PRIMARY KEY,
    policy_number           VARCHAR(20) NOT NULL UNIQUE,
    customer_id             INT NOT NULL REFERENCES customer(customer_id),
    vehicle_id              INT NOT NULL REFERENCES vehicle(vehicle_id),
    product_id              INT NOT NULL REFERENCES product(product_id),
    agent_id                INT NOT NULL REFERENCES agent(agent_id),
    branch_id               INT NOT NULL REFERENCES branch(branch_id),
    channel_id              INT NOT NULL REFERENCES sales_channel(channel_id),
    status_id               INT NOT NULL REFERENCES policy_status(status_id),
    renewed_from_policy_id  INT REFERENCES policy(policy_id),                -- renewal chain (self reference)
    start_date              DATE NOT NULL,
    end_date                DATE NOT NULL,
    installments            SMALLINT NOT NULL CHECK (installments IN (1,4,12)),
    vehicle_agreed_value    NUMERIC(14,2) NOT NULL,
    gross_premium           NUMERIC(14,2) NOT NULL,
    annual_premium          NUMERIC(14,2) NOT NULL,
    issued_at               TIMESTAMP NOT NULL,
    cancellation_date       DATE,
    cancellation_reason     VARCHAR(20) CHECK (cancellation_reason IN
                              ('NON_PAYMENT','CUSTOMER_REQUEST','VEHICLE_SOLD','FRAUD_SUSPECTED')),
    created_at              TIMESTAMP NOT NULL DEFAULT now(),
    updated_at              TIMESTAMP NOT NULL DEFAULT now(),
    CHECK (end_date > start_date),
    CHECK (cancellation_date IS NULL OR cancellation_date BETWEEN start_date AND end_date)
);

CREATE TABLE policy_coverage (
    policy_id       INT NOT NULL REFERENCES policy(policy_id),
    coverage_id     INT NOT NULL REFERENCES coverage(coverage_id),
    insured_amount  NUMERIC(14,2) NOT NULL,
    deductible      NUMERIC(14,2) NOT NULL DEFAULT 0,
    premium_amount  NUMERIC(14,2) NOT NULL,
    PRIMARY KEY (policy_id, coverage_id)
);

CREATE TABLE policy_driver (
    policy_id     INT NOT NULL REFERENCES policy(policy_id),
    driver_id     INT NOT NULL REFERENCES driver(driver_id),
    driver_role   VARCHAR(10) NOT NULL CHECK (driver_role IN ('PRIMARY','SECONDARY')),
    relationship  VARCHAR(15) NOT NULL,
    PRIMARY KEY (policy_id, driver_id)
);

CREATE TABLE policy_discount (
    policy_id    INT NOT NULL REFERENCES policy(policy_id),
    discount_id  INT NOT NULL REFERENCES discount(discount_id),
    PRIMARY KEY (policy_id, discount_id)
);

CREATE TABLE policy_endorsement (
    endorsement_id    SERIAL PRIMARY KEY,
    policy_id         INT NOT NULL REFERENCES policy(policy_id),
    endorsement_date  DATE NOT NULL,
    endorsement_type  VARCHAR(20) NOT NULL
                      CHECK (endorsement_type IN ('ADD_COVERAGE','CHANGE_PLATE','CHANGE_DRIVER','UPDATE_VALUE','ADDRESS_CHANGE')),
    premium_delta     NUMERIC(14,2) NOT NULL,
    description       VARCHAR(200)
);

CREATE TABLE policy_status_history (
    history_id           SERIAL PRIMARY KEY,
    policy_id            INT NOT NULL REFERENCES policy(policy_id),
    status_id            INT NOT NULL REFERENCES policy_status(status_id),
    changed_at           TIMESTAMP NOT NULL,
    changed_by_agent_id  INT REFERENCES agent(agent_id),
    note                 VARCHAR(100)
);

-- =====================================================================
-- 6. BILLING
-- =====================================================================
CREATE TABLE payment_method (
    method_id  SERIAL PRIMARY KEY,
    name       VARCHAR(20) NOT NULL UNIQUE
);

CREATE TABLE invoice (
    invoice_id          SERIAL PRIMARY KEY,
    policy_id           INT NOT NULL REFERENCES policy(policy_id),
    installment_number  SMALLINT NOT NULL,
    issue_date          DATE NOT NULL,
    due_date            DATE NOT NULL,
    amount              NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    status              VARCHAR(10) NOT NULL CHECK (status IN ('PENDING','PAID','OVERDUE')),
    created_at          TIMESTAMP NOT NULL DEFAULT now(),
    UNIQUE (policy_id, installment_number)
);

CREATE TABLE payment (
    payment_id  SERIAL PRIMARY KEY,
    invoice_id  INT NOT NULL REFERENCES invoice(invoice_id),
    method_id   INT NOT NULL REFERENCES payment_method(method_id),
    paid_at     DATE NOT NULL,
    amount      NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    created_at  TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE refund (
    refund_id    SERIAL PRIMARY KEY,
    policy_id    INT NOT NULL REFERENCES policy(policy_id),
    refund_date  DATE NOT NULL,
    amount       NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    reason       VARCHAR(20) NOT NULL
);

-- =====================================================================
-- 7. REINSURANCE
-- =====================================================================
CREATE TABLE reinsurer (
    reinsurer_id  SERIAL PRIMARY KEY,
    name          VARCHAR(80) NOT NULL UNIQUE,
    country       VARCHAR(40) NOT NULL,
    rating        VARCHAR(5)  NOT NULL
);

CREATE TABLE reinsurance_treaty (
    treaty_id           SERIAL PRIMARY KEY,
    name                VARCHAR(80) NOT NULL UNIQUE,
    valid_from          DATE NOT NULL,
    valid_to            DATE NOT NULL,
    cession_pct         NUMERIC(4,3) NOT NULL,
    min_insured_amount  NUMERIC(14,2) NOT NULL
);

CREATE TABLE treaty_participant (
    treaty_id     INT NOT NULL REFERENCES reinsurance_treaty(treaty_id),
    reinsurer_id  INT NOT NULL REFERENCES reinsurer(reinsurer_id),
    share_pct     NUMERIC(4,3) NOT NULL,
    PRIMARY KEY (treaty_id, reinsurer_id)
);

CREATE TABLE policy_reinsurance (
    policy_id      INT NOT NULL REFERENCES policy(policy_id),
    treaty_id      INT NOT NULL REFERENCES reinsurance_treaty(treaty_id),
    ceded_premium  NUMERIC(14,2) NOT NULL,
    PRIMARY KEY (policy_id, treaty_id)
);

-- =====================================================================
-- 8. CLAIMS (SINIESTROS), REPAIRS, FRAUD INVESTIGATION
-- =====================================================================
CREATE TABLE adjuster (
    adjuster_id    SERIAL PRIMARY KEY,
    supervisor_id  INT REFERENCES adjuster(adjuster_id),                    -- hierarchy
    full_name      VARCHAR(100) NOT NULL,
    specialty      VARCHAR(20) NOT NULL CHECK (specialty IN ('SUPERVISOR','AUTO_DAMAGE','THEFT','INJURY','FRAUD')),
    hire_date      DATE NOT NULL
);

CREATE TABLE claim_type (
    claim_type_id  SERIAL PRIMARY KEY,
    name           VARCHAR(30) NOT NULL UNIQUE
);

CREATE TABLE claim_status (
    status_id  SERIAL PRIMARY KEY,
    code       VARCHAR(15) NOT NULL UNIQUE
);

CREATE TABLE claim (
    claim_id              SERIAL PRIMARY KEY,
    claim_number          VARCHAR(20) NOT NULL UNIQUE,
    policy_id             INT NOT NULL REFERENCES policy(policy_id),
    driver_id             INT REFERENCES driver(driver_id),
    adjuster_id           INT REFERENCES adjuster(adjuster_id),
    claim_type_id         INT NOT NULL REFERENCES claim_type(claim_type_id),
    status_id             INT NOT NULL REFERENCES claim_status(status_id),
    occurred_at           TIMESTAMP NOT NULL,
    reported_at           TIMESTAMP NOT NULL,
    city_id               INT NOT NULL REFERENCES city(city_id),
    police_report_number  VARCHAR(20),
    description           VARCHAR(300),
    total_claimed         NUMERIC(14,2) NOT NULL DEFAULT 0,
    total_approved        NUMERIC(14,2),
    created_at            TIMESTAMP NOT NULL DEFAULT now(),
    updated_at            TIMESTAMP NOT NULL DEFAULT now(),
    UNIQUE (claim_id, policy_id),
    CHECK (reported_at >= occurred_at)
);

CREATE TABLE claim_coverage (
    claim_id         INT NOT NULL,
    policy_id        INT NOT NULL,
    coverage_id      INT NOT NULL,
    claimed_amount   NUMERIC(14,2) NOT NULL CHECK (claimed_amount >= 0),
    approved_amount  NUMERIC(14,2),
    PRIMARY KEY (claim_id, coverage_id),
    FOREIGN KEY (claim_id, policy_id)    REFERENCES claim(claim_id, policy_id),
    FOREIGN KEY (policy_id, coverage_id) REFERENCES policy_coverage(policy_id, coverage_id),  -- only contracted coverages
    CHECK (approved_amount IS NULL OR approved_amount <= claimed_amount)
);

CREATE TABLE claim_status_history (
    history_id   SERIAL PRIMARY KEY,
    claim_id     INT NOT NULL REFERENCES claim(claim_id),
    status_id    INT NOT NULL REFERENCES claim_status(status_id),
    changed_at   TIMESTAMP NOT NULL,
    adjuster_id  INT REFERENCES adjuster(adjuster_id)
);

CREATE TABLE claim_third_party (
    third_party_id    SERIAL PRIMARY KEY,
    claim_id          INT NOT NULL REFERENCES claim(claim_id),
    full_name         VARCHAR(100) NOT NULL,
    document_number   VARCHAR(20)  NOT NULL,
    phone             VARCHAR(20),
    plate             VARCHAR(10),
    has_injuries      BOOLEAN NOT NULL DEFAULT FALSE,
    estimated_damage  NUMERIC(14,2)
);

CREATE TABLE workshop (
    workshop_id   SERIAL PRIMARY KEY,
    name          VARCHAR(80) NOT NULL,
    city_id       INT NOT NULL REFERENCES city(city_id),
    is_partner    BOOLEAN NOT NULL,
    rating        NUMERIC(2,1) NOT NULL,
    opened_date   DATE NOT NULL
);

CREATE TABLE part (
    part_id    SERIAL PRIMARY KEY,
    name       VARCHAR(60) NOT NULL UNIQUE,
    unit_cost  NUMERIC(12,2) NOT NULL
);

CREATE TABLE repair_order (
    repair_order_id  SERIAL PRIMARY KEY,
    claim_id         INT NOT NULL REFERENCES claim(claim_id),
    workshop_id      INT NOT NULL REFERENCES workshop(workshop_id),
    opened_date      DATE NOT NULL,
    closed_date      DATE,
    labor_cost       NUMERIC(14,2) NOT NULL
);

CREATE TABLE repair_order_item (
    repair_order_id  INT NOT NULL REFERENCES repair_order(repair_order_id),
    part_id          INT NOT NULL REFERENCES part(part_id),
    quantity         INT NOT NULL CHECK (quantity > 0),
    unit_price       NUMERIC(12,2) NOT NULL,
    PRIMARY KEY (repair_order_id, part_id)
);

CREATE TABLE claim_payment (
    claim_payment_id  SERIAL PRIMARY KEY,
    claim_id          INT NOT NULL,
    coverage_id       INT NOT NULL,
    payee_type        VARCHAR(12) NOT NULL CHECK (payee_type IN ('CUSTOMER','WORKSHOP','THIRD_PARTY')),
    workshop_id       INT REFERENCES workshop(workshop_id),
    paid_at           DATE NOT NULL,
    amount            NUMERIC(14,2) NOT NULL CHECK (amount > 0),
    method_id         INT NOT NULL REFERENCES payment_method(method_id),
    FOREIGN KEY (claim_id, coverage_id) REFERENCES claim_coverage(claim_id, coverage_id)
);

CREATE TABLE fraud_investigation (
    investigation_id  SERIAL PRIMARY KEY,
    claim_id          INT NOT NULL REFERENCES claim(claim_id),
    investigator_id   INT NOT NULL REFERENCES adjuster(adjuster_id),
    trigger_reason    VARCHAR(30) NOT NULL,
    opened_date       DATE NOT NULL,
    closed_date       DATE,
    outcome           VARCHAR(20) NOT NULL CHECK (outcome IN ('OPEN','CONFIRMED_FRAUD','NOT_FRAUD','INCONCLUSIVE')),
    estimated_loss    NUMERIC(14,2)
);

-- Helper used only while generating data (dropped at the end)
CREATE FUNCTION util_pick(a text[]) RETURNS text
LANGUAGE sql VOLATILE AS $$ SELECT a[1 + floor(random() * array_length(a,1))::int] $$;

-- =====================================================================
-- 9. REFERENCE DATA
-- =====================================================================
INSERT INTO department(name) VALUES
 ('Bogota D.C.'),('Antioquia'),('Valle del Cauca'),('Atlantico'),
 ('Santander'),('Bolivar'),('Cundinamarca'),('Norte de Santander');

INSERT INTO city(department_id, name, risk_zone) VALUES
 (1,'Bogota',4),(2,'Medellin',4),(2,'Envigado',2),(2,'Bello',3),(3,'Cali',5),
 (3,'Palmira',3),(4,'Barranquilla',4),(4,'Soledad',4),(5,'Bucaramanga',2),
 (5,'Floridablanca',2),(6,'Cartagena',3),(7,'Soacha',5),(7,'Chia',1),
 (7,'Zipaquira',2),(8,'Cucuta',5);

INSERT INTO customer_segment(name) VALUES ('Standard'),('Premium'),('Young driver'),('Senior'),('Corporate');
INSERT INTO policy_status(code) VALUES ('ACTIVE'),('EXPIRED'),('CANCELLED'),('SUSPENDED');
INSERT INTO sales_channel(name) VALUES ('Agent'),('Broker'),('Digital'),('Call center'),('Bank partner');
INSERT INTO payment_method(name) VALUES ('CARD'),('TRANSFER'),('CASH'),('PSE'),('AUTO_DEBIT');
INSERT INTO claim_status(code) VALUES ('REPORTED'),('UNDER_REVIEW'),('APPROVED'),('REJECTED'),('PAID');
INSERT INTO claim_type(name) VALUES
 ('COLLISION'),('THEFT'),('GLASS'),('FIRE'),('THIRD_PARTY_DAMAGE'),('VANDALISM'),('NATURAL_EVENT'),('PERSONAL_INJURY');

INSERT INTO vehicle_brand(name) VALUES
 ('Toyota'),('Chevrolet'),('Renault'),('Mazda'),('Kia'),('Nissan'),
 ('Yamaha'),('Ford'),('Hyundai'),('Volkswagen'),('Suzuki'),('Honda');

INSERT INTO vehicle_category(name, risk_factor) VALUES
 ('Sedan',1.00),('SUV',1.10),('Hatchback',0.95),('Pickup',1.25),('Motorcycle',1.60),('Van',1.30);

INSERT INTO vehicle_model(brand_id, category_id, name, fuel_type, list_price) VALUES
 (1,1,'Corolla','HYBRID',105000000),(1,4,'Hilux','DIESEL',190000000),(1,2,'RAV4','HYBRID',170000000),(1,3,'Yaris','GASOLINE',70000000),
 (2,3,'Spark','GASOLINE',40000000),(2,2,'Tracker','GASOLINE',85000000),(2,1,'Onix','GASOLINE',68000000),(2,4,'D-Max','DIESEL',175000000),
 (3,3,'Sandero','GASOLINE',55000000),(3,2,'Duster','GASOLINE',90000000),(3,6,'Kangoo','DIESEL',78000000),(3,1,'Logan','GASOLINE',58000000),
 (4,1,'Mazda 3','GASOLINE',120000000),(4,2,'CX-30','GASOLINE',135000000),(4,2,'CX-5','GASOLINE',160000000),
 (5,3,'Picanto','GASOLINE',45000000),(5,2,'Sportage','GASOLINE',125000000),(5,1,'Rio','GASOLINE',62000000),
 (6,1,'Versa','GASOLINE',65000000),(6,4,'Frontier','DIESEL',165000000),(6,2,'Kicks','GASOLINE',92000000),
 (7,5,'FZ 150','GASOLINE',10000000),(7,5,'MT-03','GASOLINE',25000000),(7,5,'NMAX','GASOLINE',17000000),
 (8,4,'Ranger','DIESEL',195000000),(8,2,'Escape','HYBRID',140000000),
 (9,1,'Accent','GASOLINE',60000000),(9,2,'Tucson','GASOLINE',130000000),(9,6,'H1','DIESEL',150000000),
 (10,3,'Gol','GASOLINE',52000000),(10,2,'T-Cross','GASOLINE',98000000),
 (11,3,'Swift','GASOLINE',60000000),(11,2,'Vitara','GASOLINE',85000000),(11,5,'GN 125','GASOLINE',8000000),
 (12,5,'CB 190R','GASOLINE',13000000),(12,1,'Civic','GASOLINE',118000000),(12,2,'CR-V','HYBRID',175000000);

INSERT INTO product(name, base_rate) VALUES
 ('Basic',0.0120),('Standard',0.0300),('Premium',0.0450),('Motorcycle Plan',0.0350),('Commercial',0.0400);

INSERT INTO coverage(name, description, is_mandatory) VALUES
 ('Third-party liability','Damage and injuries to third parties',TRUE),
 ('Total loss - collision/fire','Total loss from collision, rollover or fire',FALSE),
 ('Total loss - theft','Total loss from theft',FALSE),
 ('Partial damage','Partial repair costs of the insured vehicle',FALSE),
 ('Glass','Windshield and window replacement',FALSE),
 ('Roadside assistance','Towing and mechanical aid',FALSE),
 ('Personal accident','Injuries to driver and passengers',FALSE),
 ('Replacement vehicle','Rental car while repairs are done',FALSE),
 ('Legal assistance','Lawyer and bail costs',FALSE);

INSERT INTO product_coverage(product_id, coverage_id, rate_weight) VALUES
 (1,1,6),(1,6,1),
 (2,1,4),(2,2,3),(2,3,3),(2,5,1),(2,6,1),
 (3,1,4),(3,2,3),(3,3,3),(3,4,4),(3,5,1),(3,6,1),(3,7,1),(3,8,1),(3,9,1),
 (4,1,3),(4,2,2),(4,3,4),(4,7,1),
 (5,1,4),(5,2,3),(5,3,3),(5,4,3),(5,6,1),(5,9,1);

INSERT INTO tariff(product_id, category_id, risk_zone, annual_rate)
SELECT p.product_id, c.category_id, z,
       round(p.base_rate * c.risk_factor * (0.85 + 0.08 * z), 5)
FROM product p CROSS JOIN vehicle_category c CROSS JOIN generate_series(1,5) z;

INSERT INTO discount(name, discount_pct) VALUES
 ('No-claims bonus',0.100),('Anti-theft device',0.050),('Multi-vehicle',0.070),
 ('Loyalty',0.050),('Digital channel',0.030);

INSERT INTO violation_type(code, description, severity_points) VALUES
 ('SPEED','Speeding',3),('RED_LIGHT','Red light',4),('DUI','Driving under the influence',10),
 ('PHONE','Phone use while driving',2),('NO_SOAT','No mandatory insurance',3),
 ('PARKING','Illegal parking',1),('LANE','Improper lane change',2),('NO_LICENSE','Driving without license',6);

INSERT INTO reinsurer(name, country, rating) VALUES
 ('Munich Re','Germany','AA'),('Swiss Re','Switzerland','AA'),
 ('Hannover Re','Germany','AA-'),('Mapfre Re','Spain','A+');

INSERT INTO reinsurance_treaty(name, valid_from, valid_to, cession_pct, min_insured_amount) VALUES
 ('Quota Share Auto 30%','2020-01-01','2099-12-31',0.300,80000000),
 ('Large Risk Surplus 50%','2020-01-01','2099-12-31',0.500,150000000);

INSERT INTO treaty_participant(treaty_id, reinsurer_id, share_pct) VALUES
 (1,1,0.500),(1,2,0.300),(1,4,0.200),
 (2,2,0.400),(2,3,0.400),(2,1,0.200);

INSERT INTO part(name, unit_cost) VALUES
 ('Front bumper',850000),('Rear bumper',780000),('Headlight',620000),('Taillight',410000),
 ('Hood',1250000),('Fender',560000),('Door panel',1450000),('Side mirror',380000),
 ('Windshield',1100000),('Radiator',720000),('AC condenser',680000),('Wheel rim',450000),
 ('Tire',380000),('Suspension arm',520000),('Shock absorber',430000),('Airbag module',2200000),
 ('Trunk lid',1180000),('Grille',290000),('Brake kit',350000),('Exhaust system',640000),
 ('Engine mount',260000),('Fuse/relay kit',150000),('Paint kit',480000),('Frame straightening kit',900000);

-- Branches and agents (hierarchy: 6 regional managers + 24 agents)
INSERT INTO branch(name, city_id, opened_date) VALUES
 ('Bogota Central',1,'2010-03-01'),('Medellin',2,'2011-06-15'),('Cali',5,'2012-02-01'),
 ('Barranquilla',7,'2013-09-10'),('Bucaramanga',9,'2015-04-20'),('Cartagena',11,'2016-08-05');

INSERT INTO agent(branch_id, manager_id, full_name, hire_date, commission_rate)
SELECT CASE WHEN g <= 6 THEN g ELSE 1 + (g % 6) END,
       CASE WHEN g <= 6 THEN NULL ELSE 1 + ((g - 7) % 6) END,
       util_pick(ARRAY['Laura','Carlos','Andrea','Felipe','Diana','Mauricio','Paola','Ricardo']) || ' ' ||
       util_pick(ARRAY['Gomez','Ramirez','Torres','Castro','Rojas','Moreno','Ortiz','Jimenez']),
       DATE '2012-01-01' + (g * 97 % 3000),
       CASE WHEN g <= 6 THEN 0.0200 ELSE 0.0800 END
FROM generate_series(1,30) g ORDER BY g;

-- Adjusters: 4 supervisors, 12 field adjusters, 4 fraud investigators (ids 17-20)
INSERT INTO adjuster(supervisor_id, full_name, specialty, hire_date)
SELECT CASE WHEN g <= 4 THEN NULL ELSE 1 + (g % 4) END,
       util_pick(ARRAY['Sergio','Marcela','Hector','Liliana','Oscar','Patricia','Julian','Monica']) || ' ' ||
       util_pick(ARRAY['Bernal','Acosta','Pardo','Leon','Quintero','Salazar','Pineda','Ruiz']),
       CASE WHEN g <= 4 THEN 'SUPERVISOR'
            WHEN g <= 8 THEN 'AUTO_DAMAGE'
            WHEN g <= 12 THEN 'THEFT'
            WHEN g <= 16 THEN 'INJURY'
            ELSE 'FRAUD' END,
       DATE '2014-01-01' + (g * 211 % 3500)
FROM generate_series(1,20) g ORDER BY g;

-- Workshops: ids 1-4 are the "suspicious" ones used by the fraud patterns
INSERT INTO workshop(name, city_id, is_partner, rating, opened_date)
SELECT CASE g WHEN 1 THEN 'Taller Express Norte' WHEN 2 THEN 'Colision Total SAS'
              WHEN 3 THEN 'Latoneria El Rapido'  WHEN 4 THEN 'Mecanica Premium Car'
              ELSE 'Taller ' || util_pick(ARRAY['Central','Del Sur','Los Andes','Prime','Auto Pro','Motors']) || ' ' || g END,
       1 + (g * 7 % 15),
       CASE WHEN g IN (3,4) THEN FALSE ELSE random() < 0.8 END,
       round((3.0 + random() * 2)::numeric, 1),
       DATE '2005-01-01' + (g * 313 % 5000)
FROM generate_series(1,25) g ORDER BY g;

-- =====================================================================
-- 10. GENERATED DATA: CUSTOMERS, ADDRESSES, DRIVERS
-- =====================================================================
SELECT setseed(0.42);

-- 3000 customers.
-- Fraud ring: customers with id % 30 = 7 (100 customers) share 25 phones and 25 addresses.
INSERT INTO customer(document_number, first_name, last_name, birth_date, gender, email, phone,
                     segment_id, referred_by_customer_id, created_at, updated_at)
SELECT (10000000 + s.g)::text,
       util_pick(ARRAY['Juan','Maria','Pedro','Ana','Luis','Sofia','Camilo','Valentina','Jorge','Paula',
                       'Andres','Laura','Carlos','Diana','Felipe','Daniela','Santiago','Natalia','Mateo','Carolina']),
       util_pick(ARRAY['Garcia','Rodriguez','Martinez','Lopez','Hernandez','Perez','Sanchez','Diaz','Vargas','Mejia',
                       'Gomez','Ramirez','Torres','Rojas','Castro','Moreno','Ortiz','Jimenez','Cardenas','Suarez']),
       s.b,
       CASE WHEN random() < 0.5 THEN 'F' ELSE 'M' END,
       'customer' || s.g || '@example.com',
       CASE WHEN s.g % 30 = 7 THEN '3009990' || lpad(((s.g / 30) % 25)::text, 3, '0')
            ELSE '3' || lpad(floor(random() * 1000000000)::bigint::text, 9, '0') END,
       CASE WHEN EXTRACT(YEAR FROM age(s.b)) < 26 THEN 3
            WHEN EXTRACT(YEAR FROM age(s.b)) >= 65 THEN 4
            WHEN random() < 0.08 THEN 5
            WHEN random() < 0.25 THEN 2
            ELSE 1 END,
       CASE WHEN s.g > 10 AND random() < 0.10 THEN 1 + floor(random() * (s.g - 1))::int END,
       s.created, s.created
FROM (SELECT g,
             DATE '1950-01-01' + floor(random() * 20800)::int AS b,
             (now() - random() * interval '1500 days')::timestamp AS created
      FROM generate_series(1,3000) g) s
ORDER BY s.g;

-- Addresses: 1-3000 home, 3001-3025 shared by ring customers, 3026-4025 work
INSERT INTO address(address_id, city_id, street, neighborhood)
SELECT g, 1 + floor(random() * 15)::int,
       'Calle ' || (1 + floor(random() * 170))::int || ' # ' || (1 + floor(random() * 100))::int || '-' || (1 + floor(random() * 99))::int,
       util_pick(ARRAY['Centro','Norte','Sur','Chapinero','Laureles','El Poblado','San Fernando','Granada','Cabecera','Bocagrande'])
FROM generate_series(1,4025) g;

INSERT INTO customer_address(customer_id, address_id, address_type, is_primary, valid_from)
SELECT customer_id,
       CASE WHEN customer_id % 30 = 7 THEN 3001 + ((customer_id / 30) % 25) ELSE customer_id END,
       'HOME', TRUE, created_at::date
FROM customer
UNION ALL
SELECT customer_id, 3025 + customer_id / 3, 'WORK', FALSE, created_at::date
FROM customer WHERE customer_id % 3 = 0;

-- Drivers: every customer is a driver (same id) + 600 drivers who are not customers
INSERT INTO driver(customer_id, document_number, first_name, last_name, birth_date,
                   license_number, license_category, license_issued_date)
SELECT c.customer_id, c.document_number, c.first_name, c.last_name, c.birth_date,
       'LIC' || lpad(c.customer_id::text, 8, '0'),
       util_pick(ARRAY['B1','B1','B1','C1','A2']),
       LEAST(CURRENT_DATE - 60, c.birth_date + (18 * 365 + floor(random() * 3000))::int)
FROM customer c ORDER BY c.customer_id;

INSERT INTO driver(customer_id, document_number, first_name, last_name, birth_date,
                   license_number, license_category, license_issued_date)
SELECT NULL, 'D' || (5000000 + g),
       util_pick(ARRAY['Juan','Maria','Pedro','Ana','Luis','Sofia','Camilo','Valentina']),
       util_pick(ARRAY['Garcia','Rodriguez','Martinez','Lopez','Hernandez','Perez','Sanchez','Diaz']),
       b.b, 'LIC9' || lpad(g::text, 7, '0'),
       util_pick(ARRAY['B1','B1','C1','A2']),
       LEAST(CURRENT_DATE - 60, b.b + (18 * 365 + floor(random() * 2000))::int)
FROM (SELECT g, DATE '1955-01-01' + floor(random() * 18000)::int AS b FROM generate_series(1,600) g) b
ORDER BY g;

INSERT INTO traffic_violation(driver_id, violation_type_id, violation_date, fine_amount, city_id)
SELECT d.driver_id, 1 + floor(random() * 8)::int,
       GREATEST(d.license_issued_date + 30, CURRENT_DATE - floor(random() * 1800)::int),
       round((200000 + random() * 2500000)::numeric, -3),
       1 + floor(random() * 15)::int
FROM driver d CROSS JOIN generate_series(1,4) n
WHERE random() < CASE WHEN d.driver_id % 11 = 0 THEN 0.55 ELSE 0.12 END;

-- =====================================================================
-- 11. VEHICLES AND OWNERSHIP HISTORY
-- =====================================================================
INSERT INTO vehicle(model_id, plate, vin, model_year, color, registered_city_id, created_at)
SELECT 1 + floor(random() * 37)::int,
       chr(65 + g % 26) || chr(65 + (g / 26) % 26) || chr(65 + (g / 676) % 26) || lpad((g % 1000)::text, 3, '0'),
       'VIN' || lpad(g::text, 14, '0'),
       EXTRACT(YEAR FROM CURRENT_DATE)::int - 1 - floor(random() * 14)::int,
       util_pick(ARRAY['White','Black','Gray','Red','Blue','Silver']),
       1 + floor(random() * 15)::int,
       (now() - random() * interval '1500 days')::timestamp
FROM generate_series(1,4000) g ORDER BY g;

-- 4000 vehicles for 3000 customers; 1 in 7 vehicles was sold to the current owner
INSERT INTO vehicle_ownership(vehicle_id, customer_id, owned_from, owned_to)
SELECT vehicle_id,
       CASE WHEN vehicle_id % 7 = 0 THEN 1 + ((vehicle_id * 13) % 3000) ELSE 1 + ((vehicle_id - 1) % 3000) END,
       DATE '2015-01-01',
       CASE WHEN vehicle_id % 7 = 0 THEN CURRENT_DATE - 100 - (vehicle_id * 37 % 900) END
FROM vehicle
UNION ALL
SELECT vehicle_id, 1 + ((vehicle_id - 1) % 3000), CURRENT_DATE - 100 - (vehicle_id * 37 % 900), NULL
FROM vehicle WHERE vehicle_id % 7 = 0;

INSERT INTO vehicle_valuation(vehicle_id, valuation_date, market_value)
SELECT v.vehicle_id, d.vd,
       round(m.list_price * GREATEST(0.3, LEAST(1, 1 - 0.09 * (EXTRACT(YEAR FROM d.vd) - v.model_year))), -5)
FROM vehicle v
JOIN vehicle_model m ON m.model_id = v.model_id
CROSS JOIN LATERAL (SELECT (date_trunc('year', CURRENT_DATE) - y * interval '1 year')::date AS vd
                    FROM generate_series(0,3) y) d;

-- =====================================================================
-- 12. POLICIES (1-3 yearly terms per vehicle, renewal chains)
-- =====================================================================
DROP TABLE IF EXISTS _terms;
CREATE TEMP TABLE _terms AS
SELECT x.vehicle_id, g.k, x.n_terms,
       (CURRENT_DATE - 365 * (x.n_terms - 1) - x.off + 365 * g.k)::date AS start_date,
       random() AS r_prod, random() AS r_cancel, random() AS r_susp, random() AS r_agent,
       random() AS r_chan, random() AS r_plan, random() AS r_reason, random() AS r_cdays
FROM (SELECT vehicle_id, 1 + floor(random() * 3)::int AS n_terms, floor(random() * 365)::int AS off
      FROM vehicle) x
CROSS JOIN LATERAL generate_series(0, x.n_terms - 1) AS g(k);

DROP TABLE IF EXISTS _pol_raw;
CREATE TEMP TABLE _pol_raw AS
SELECT row_number() OVER (ORDER BY t.start_date, t.vehicle_id)::int AS policy_id,
       t.vehicle_id, t.k, t.n_terms, t.start_date, (t.start_date + 365) AS end_date,
       o.customer_id, ci.risk_zone, m.category_id, v.model_year, m.list_price,
       CASE WHEN m.category_id = 5 THEN 4
            WHEN m.category_id IN (4,6) AND t.r_prod < 0.4 THEN 5
            WHEN t.r_prod < 0.30 THEN 1
            WHEN t.r_prod < 0.65 THEN 2
            ELSE 3 END AS product_id,
       (t.k = t.n_terms - 1 AND t.r_cancel < 0.07 AND t.start_date + 60 <= CURRENT_DATE) AS is_cancel,
       (t.k = t.n_terms - 1 AND t.r_susp < 0.02 AND t.start_date + 45 <= CURRENT_DATE) AS is_susp,
       1 + floor(t.r_agent * 30)::int AS agent_id,
       CASE WHEN t.r_chan < 0.40 THEN 1 WHEN t.r_chan < 0.55 THEN 2 WHEN t.r_chan < 0.80 THEN 3
            WHEN t.r_chan < 0.92 THEN 4 ELSE 5 END AS channel_id,
       CASE WHEN t.r_plan < 0.50 THEN 12 WHEN t.r_plan < 0.75 THEN 4 ELSE 1 END AS installments,
       t.start_date + 60 + floor(t.r_cdays * (LEAST(300, GREATEST(0, CURRENT_DATE - t.start_date - 60)) + 1))::int AS cancel_date,
       CASE WHEN t.r_reason < 0.45 THEN 'NON_PAYMENT' WHEN t.r_reason < 0.75 THEN 'CUSTOMER_REQUEST'
            WHEN t.r_reason < 0.92 THEN 'VEHICLE_SOLD' ELSE 'FRAUD_SUSPECTED' END AS cancel_reason
FROM _terms t
JOIN vehicle v        ON v.vehicle_id = t.vehicle_id
JOIN vehicle_model m  ON m.model_id   = v.model_id
JOIN city ci          ON ci.city_id   = v.registered_city_id
JOIN vehicle_ownership o ON o.vehicle_id = t.vehicle_id
                        AND o.owned_from <= t.start_date
                        AND (o.owned_to IS NULL OR o.owned_to > t.start_date);

INSERT INTO policy(policy_id, policy_number, customer_id, vehicle_id, product_id, agent_id, branch_id,
                   channel_id, status_id, start_date, end_date, installments, vehicle_agreed_value,
                   gross_premium, annual_premium, issued_at, cancellation_date, cancellation_reason,
                   created_at, updated_at)
SELECT r.policy_id, 'POL-' || lpad(r.policy_id::text, 7, '0'), r.customer_id, r.vehicle_id, r.product_id,
       a.agent_id, a.branch_id, r.channel_id,
       CASE WHEN r.is_cancel THEN 3 WHEN r.is_susp AND r.end_date > CURRENT_DATE THEN 4
            WHEN r.end_date <= CURRENT_DATE THEN 2 ELSE 1 END,
       r.start_date, r.end_date, r.installments,
       agreed.v,
       round(agreed.v * tf.annual_rate, -2),
       round(agreed.v * tf.annual_rate, -2),
       (r.start_date - (r.policy_id % 10))::timestamp + interval '9 hours',
       CASE WHEN r.is_cancel THEN r.cancel_date END,
       CASE WHEN r.is_cancel THEN r.cancel_reason END,
       (r.start_date - (r.policy_id % 10))::timestamp + interval '9 hours',
       (r.start_date - (r.policy_id % 10))::timestamp + interval '9 hours'
FROM _pol_raw r
JOIN agent a  ON a.agent_id = r.agent_id
JOIN tariff tf ON tf.product_id = r.product_id AND tf.category_id = r.category_id AND tf.risk_zone = r.risk_zone
CROSS JOIN LATERAL (SELECT round(r.list_price * GREATEST(0.3, LEAST(1, 1 - 0.09 * (EXTRACT(YEAR FROM r.start_date) - r.model_year))), -5) AS v) agreed
ORDER BY r.policy_id;

-- renewal chain
UPDATE policy p SET renewed_from_policy_id = prev.policy_id
FROM policy prev
WHERE prev.vehicle_id = p.vehicle_id AND prev.end_date = p.start_date;

-- discounts and final premium
INSERT INTO policy_discount(policy_id, discount_id)
SELECT p.policy_id, d.discount_id
FROM policy p CROSS JOIN discount d
WHERE random() < CASE d.discount_id WHEN 1 THEN 0.25 WHEN 2 THEN 0.15 WHEN 3 THEN 0.10 WHEN 4 THEN 0.20 ELSE 0.15 END;

UPDATE policy p
SET annual_premium = round(p.gross_premium * (1 - LEAST(0.25, x.pct)), -2)
FROM (SELECT pd.policy_id, SUM(d.discount_pct) AS pct
      FROM policy_discount pd JOIN discount d USING (discount_id) GROUP BY pd.policy_id) x
WHERE x.policy_id = p.policy_id;

INSERT INTO policy_coverage(policy_id, coverage_id, insured_amount, deductible, premium_amount)
SELECT p.policy_id, pc.coverage_id,
       CASE pc.coverage_id WHEN 1 THEN 500000000 WHEN 2 THEN p.vehicle_agreed_value
            WHEN 3 THEN p.vehicle_agreed_value WHEN 4 THEN p.vehicle_agreed_value
            WHEN 5 THEN 5000000 WHEN 6 THEN 1000000 WHEN 7 THEN 100000000
            WHEN 8 THEN 3000000 WHEN 9 THEN 10000000 END,
       CASE pc.coverage_id WHEN 2 THEN round(p.vehicle_agreed_value * 0.10, -3)
            WHEN 3 THEN round(p.vehicle_agreed_value * 0.10, -3)
            WHEN 4 THEN round(p.vehicle_agreed_value * 0.05, -3)
            WHEN 5 THEN 100000 ELSE 0 END,
       round(p.annual_premium * pc.rate_weight / SUM(pc.rate_weight) OVER (PARTITION BY p.policy_id), 2)
FROM policy p JOIN product_coverage pc ON pc.product_id = p.product_id;

-- drivers per policy
INSERT INTO policy_driver(policy_id, driver_id, driver_role, relationship)
SELECT p.policy_id, d.driver_id, 'PRIMARY', 'SELF'
FROM policy p JOIN driver d ON d.customer_id = p.customer_id;

INSERT INTO policy_driver(policy_id, driver_id, driver_role, relationship)
SELECT p.policy_id, x.driver_id, 'SECONDARY',
       util_pick(ARRAY['SPOUSE','CHILD','SIBLING','EMPLOYEE'])
FROM policy p
JOIN driver x ON x.customer_id IS NULL
             AND x.driver_id = (SELECT min(driver_id) FROM driver WHERE customer_id IS NULL) + (p.policy_id * 17) % 600
WHERE random() < 0.25;

-- status history
INSERT INTO policy_status_history(policy_id, status_id, changed_at, changed_by_agent_id, note)
SELECT policy_id, 1, issued_at, agent_id, 'Policy issued' FROM policy
UNION ALL SELECT policy_id, 2, end_date::timestamp, NULL, 'Term ended'            FROM policy WHERE status_id = 2
UNION ALL SELECT policy_id, 3, cancellation_date::timestamp, NULL, cancellation_reason FROM policy WHERE status_id = 3
UNION ALL SELECT policy_id, 4, (start_date + 45)::timestamp, NULL, 'Suspended for non-payment' FROM policy WHERE status_id = 4;

-- reinsurance (high agreed values are ceded)
INSERT INTO policy_reinsurance(policy_id, treaty_id, ceded_premium)
SELECT p.policy_id, t.treaty_id, round(p.annual_premium * t.cession_pct, 2)
FROM policy p
JOIN reinsurance_treaty t ON p.start_date BETWEEN t.valid_from AND t.valid_to
                         AND p.vehicle_agreed_value >= t.min_insured_amount
WHERE t.treaty_id = CASE WHEN p.vehicle_agreed_value >= 150000000 THEN 2 ELSE 1 END;

-- =====================================================================
-- 13. BILLING
-- =====================================================================
INSERT INTO invoice(policy_id, installment_number, issue_date, due_date, amount, status)
SELECT p.policy_id, i, d.due_date - 10, d.due_date, round(p.annual_premium / p.installments, 2),
       CASE WHEN d.due_date > CURRENT_DATE THEN 'PENDING'
            WHEN p.status_id = 4 AND d.due_date >= p.start_date + 30 THEN 'OVERDUE'
            WHEN p.cancellation_reason = 'NON_PAYMENT' AND d.due_date >= p.cancellation_date - 45 THEN 'OVERDUE'
            WHEN random() < 0.03 THEN 'OVERDUE'
            ELSE 'PAID' END
FROM policy p
CROSS JOIN LATERAL generate_series(1, p.installments) i
CROSS JOIN LATERAL (SELECT (p.start_date + ((i - 1) * 365 / p.installments))::date AS due_date) d
WHERE p.cancellation_date IS NULL OR d.due_date < p.cancellation_date;

INSERT INTO payment(invoice_id, method_id, paid_at, amount)
SELECT i.invoice_id, 1 + floor(random() * 5)::int,
       LEAST(CURRENT_DATE, i.due_date + CASE WHEN random() < 0.08 THEN 5 + floor(random() * 35)::int
                                             ELSE floor(random() * 4)::int - 2 END),
       i.amount
FROM invoice i WHERE i.status = 'PAID';

INSERT INTO refund(policy_id, refund_date, amount, reason)
SELECT policy_id, LEAST(CURRENT_DATE, cancellation_date + 7),
       round(annual_premium * (end_date - cancellation_date) / 365.0 * 0.8, -2), cancellation_reason
FROM policy
WHERE status_id = 3 AND cancellation_reason IN ('CUSTOMER_REQUEST','VEHICLE_SOLD')
  AND random() < 0.75 AND end_date > cancellation_date;

-- =====================================================================
-- 14. CLAIMS WITH EMBEDDED RISK / FRAUD PATTERNS
-- ---------------------------------------------------------------------
--  Patterns (profile in the temporary seed table, NOT stored in claim):
--   EARLY_THEFT : theft total-loss claim 2-27 days after policy start,
--                 reported late, no police report, ~100% of insured value,
--                 night time, coverage "added" days before (endorsement).
--                 Mostly on ring customers.
--   RING        : ring customers' collision/third-party claims where the
--                 third party comes from a pool of 15 recurring persons
--                 (same document/plate/phone, phone shared with customers).
--   SERIAL      : customers with id % 47 = 5 file 2-4 small claims per policy.
--   INFLATED    : partial damage / total loss claimed at 90-100% of value,
--                 no police report, late reporting.
--   LAPSE       : claim filed days before a NON_PAYMENT cancellation.
--   Workshops 1-4 charge inflated parts/labor (x1.6-2.3) and attract the
--   fraud-profile claims. Ring customers also share addresses and phones.
-- =====================================================================
DROP TABLE IF EXISTS _pol;
CREATE TEMP TABLE _pol AS
SELECT p.policy_id, p.customer_id, p.vehicle_id, p.start_date, p.end_date, p.status_id,
       p.cancellation_date, p.cancellation_reason,
       LEAST(p.end_date - 1, COALESCE(p.cancellation_date, p.end_date - 1), CURRENT_DATE - 1) AS last_day,
       EXTRACT(YEAR FROM age(c.birth_date))::int AS cust_age,
       ci.risk_zone, v.registered_city_id AS city_id,
       (p.customer_id % 30 = 7) AS is_ring,
       (p.customer_id % 47 = 5) AS is_serial
FROM policy p
JOIN customer c ON c.customer_id = p.customer_id
JOIN vehicle v  ON v.vehicle_id = p.vehicle_id
JOIN city ci    ON ci.city_id = v.registered_city_id;


DROP TABLE IF EXISTS _cs;
CREATE TEMP TABLE _cs (
    seed_id       SERIAL,
    claim_id      INT,
    policy_id     INT,
    customer_id   INT,
    city_id       INT,
    coverage_id   INT,
    claim_type_id INT,
    profile       TEXT,
    claim_date    DATE,
    delay_days    INT,
    police        BOOLEAN,
    est_frac      NUMERIC,
    hour_of_day   INT,
    status_id     INT,
    workshop_id   INT
);

-- normal claims (frequency depends on driver age and risk zone)
INSERT INTO _cs(policy_id, customer_id, city_id, coverage_id, claim_date)
SELECT p.policy_id, p.customer_id, p.city_id, cov.coverage_id,
       p.start_date + 20 + floor(random() * (p.last_day - p.start_date - 19))::int
FROM _pol p
CROSS JOIN LATERAL (SELECT pc.coverage_id FROM policy_coverage pc
                    WHERE pc.policy_id = p.policy_id AND pc.coverage_id IN (1,2,3,4,5,7)
                    ORDER BY random() LIMIT 1) cov
WHERE p.last_day - p.start_date >= 20
  AND random() < 0.10 + CASE WHEN p.cust_age < 26 THEN 0.08 WHEN p.cust_age > 65 THEN 0.02 ELSE 0 END
                      + CASE WHEN p.risk_zone >= 4 THEN 0.04 ELSE 0 END;

-- EARLY_THEFT
INSERT INTO _cs(policy_id, customer_id, city_id, coverage_id, profile, claim_date, delay_days, police, est_frac, hour_of_day)
SELECT p.policy_id, p.customer_id, p.city_id, 3, 'EARLY_THEFT',
       p.start_date + 2 + floor(random() * 25)::int, 4 + floor(random() * 20)::int,
       random() < 0.12, 0.9 + random() * 0.1, floor(random() * 6)::int
FROM _pol p
WHERE p.start_date + 30 <= CURRENT_DATE AND p.status_id <> 3
  AND EXISTS (SELECT 1 FROM policy_coverage pc WHERE pc.policy_id = p.policy_id AND pc.coverage_id = 3)
  AND random() < CASE WHEN p.is_ring THEN 0.22 ELSE 0.006 END;

-- SERIAL claimants
INSERT INTO _cs(policy_id, customer_id, city_id, coverage_id, profile, claim_date, delay_days, police, est_frac)
SELECT p.policy_id, p.customer_id, p.city_id, cov.coverage_id, 'SERIAL',
       p.start_date + 15 + floor(random() * (p.last_day - p.start_date - 14))::int,
       floor(random() * 3)::int, random() < 0.2, 0.01 + random() * 0.03
FROM _pol p
CROSS JOIN generate_series(1,4) n
CROSS JOIN LATERAL (SELECT pc.coverage_id FROM policy_coverage pc
                    WHERE pc.policy_id = p.policy_id AND pc.coverage_id IN (1,2,4,5)
                    ORDER BY random() LIMIT 1) cov
WHERE p.is_serial AND p.last_day - p.start_date >= 15 AND random() < 0.6;

-- RING (third-party ring around ring customers)
INSERT INTO _cs(policy_id, customer_id, city_id, coverage_id, profile, claim_date, delay_days, police, est_frac)
SELECT p.policy_id, p.customer_id, p.city_id, cov.coverage_id, 'RING',
       p.start_date + 20 + floor(random() * (p.last_day - p.start_date - 19))::int,
       floor(random() * 3)::int, random() < 0.8, 0.04 + random() * 0.08
FROM _pol p
CROSS JOIN LATERAL (SELECT pc.coverage_id FROM policy_coverage pc
                    WHERE pc.policy_id = p.policy_id AND pc.coverage_id IN (1,4)
                    ORDER BY random() LIMIT 1) cov
WHERE p.is_ring AND p.last_day - p.start_date >= 20 AND random() < 0.30;

-- LAPSE (claim right before a non-payment cancellation)
INSERT INTO _cs(policy_id, customer_id, city_id, coverage_id, profile, claim_date)
SELECT p.policy_id, p.customer_id, p.city_id, cov.coverage_id, 'LAPSE',
       p.cancellation_date - 1 - floor(random() * 12)::int
FROM _pol p
CROSS JOIN LATERAL (SELECT pc.coverage_id FROM policy_coverage pc
                    WHERE pc.policy_id = p.policy_id AND pc.coverage_id IN (1,2,3,4,5,7)
                    ORDER BY random() LIMIT 1) cov
WHERE p.status_id = 3 AND p.cancellation_reason = 'NON_PAYMENT' AND p.cancellation_date - 1 <= CURRENT_DATE - 1
  AND random() < 0.35;

-- INFLATED (a few normal damage claims become inflated)
UPDATE _cs SET profile = 'INFLATED', est_frac = 0.9 + random() * 0.1, police = FALSE,
               delay_days = 8 + floor(random() * 20)::int
WHERE profile IS NULL AND coverage_id IN (2,4) AND random() < 0.04;

-- derived attributes
UPDATE _cs SET claim_type_id = CASE coverage_id
    WHEN 1 THEN 5
    WHEN 2 THEN CASE WHEN random() < 0.8 THEN 1 ELSE 4 END
    WHEN 3 THEN 2
    WHEN 4 THEN CASE WHEN random() < 0.7 THEN 1 WHEN random() < 0.5 THEN 6 ELSE 7 END
    WHEN 5 THEN 3
    WHEN 7 THEN 8 END;

UPDATE _cs SET est_frac = CASE coverage_id
    WHEN 1 THEN 0.001 + random() * 0.07
    WHEN 2 THEN 0.10 + random() * 0.80
    WHEN 3 THEN 0.80 + random() * 0.20
    WHEN 4 THEN 0.02 + random() * 0.20
    WHEN 5 THEN 0.10 + random() * 0.50
    WHEN 7 THEN 0.02 + random() * 0.28 END
WHERE est_frac IS NULL;

UPDATE _cs SET delay_days = CASE WHEN random() < 0.8 THEN floor(random() * 3)::int
                                 ELSE 3 + floor(random() * 10)::int END
WHERE delay_days IS NULL;
UPDATE _cs SET delay_days = LEAST(delay_days, CURRENT_DATE - 1 - claim_date);

UPDATE _cs SET police = (claim_type_id IN (1,2,4,6) AND random() < 0.8) WHERE police IS NULL;
UPDATE _cs SET hour_of_day = CASE WHEN claim_type_id = 2 THEN floor(random() * 24)::int
                                  ELSE 6 + floor(random() * 17)::int END
WHERE hour_of_day IS NULL;

-- final status by claim age (fraud-profile claims are rejected / reviewed more)
UPDATE _cs c SET status_id = CASE
    WHEN q.age < 3  THEN 1
    WHEN q.age < 15 THEN 2
    WHEN c.profile IS NOT NULL AND q.r < 0.25 THEN 4
    WHEN c.profile IS NOT NULL AND q.r < 0.35 THEN 2
    WHEN c.profile IS NULL AND q.r < 0.12 THEN 4
    WHEN q.age < 30 THEN 3
    WHEN random() < 0.04 THEN 3
    ELSE 5 END
FROM (SELECT seed_id, CURRENT_DATE - (claim_date + delay_days) AS age, random() AS r FROM _cs) q
WHERE q.seed_id = c.seed_id;

-- stable claim ids ordered by date
UPDATE _cs c SET claim_id = q.rn
FROM (SELECT seed_id, row_number() OVER (ORDER BY claim_date, seed_id)::int AS rn FROM _cs) q
WHERE q.seed_id = c.seed_id;

-- workshop assignment for damage claims (fraud-profile claims favour workshops 1-4)
UPDATE _cs SET workshop_id = CASE
    WHEN profile IS NOT NULL AND random() < 0.7 THEN 1 + floor(random() * 4)::int
    WHEN random() < 0.06 THEN 1 + floor(random() * 4)::int
    ELSE 5 + floor(random() * 21)::int END
WHERE coverage_id IN (2,4) AND claim_type_id IN (1,4,6,7) AND status_id IN (2,3,5) AND random() < 0.88;

INSERT INTO claim(claim_id, claim_number, policy_id, driver_id, adjuster_id, claim_type_id, status_id,
                  occurred_at, reported_at, city_id, police_report_number, description, created_at, updated_at)
SELECT c.claim_id, 'CLM-' || lpad(c.claim_id::text, 7, '0'), c.policy_id, d.driver_id,
       5 + floor(random() * 12)::int, c.claim_type_id, c.status_id,
       t.occurred,
       LEAST(t.occurred + c.delay_days * interval '1 day' + make_interval(hours => 1 + floor(random() * 6)::int),
             now()::timestamp),
       CASE WHEN random() < 0.85 THEN c.city_id ELSE 1 + floor(random() * 15)::int END,
       CASE WHEN c.police THEN 'PR-' || lpad(c.claim_id::text, 8, '0') END,
       (ARRAY['COLLISION','THEFT','GLASS','FIRE','THIRD_PARTY_DAMAGE','VANDALISM','NATURAL_EVENT','PERSONAL_INJURY'])[c.claim_type_id]
         || ' reported by policyholder',
       now()::timestamp, now()::timestamp
FROM _cs c
CROSS JOIN LATERAL (SELECT (c.claim_date::timestamp + make_interval(hours => c.hour_of_day, mins => floor(random() * 60)::int)) AS occurred) t
CROSS JOIN LATERAL (SELECT pd.driver_id FROM policy_driver pd
                    WHERE pd.policy_id = c.policy_id ORDER BY random() LIMIT 1) d
ORDER BY c.claim_id;

UPDATE claim SET created_at = reported_at, updated_at = reported_at;

-- coverages affected by each claim
INSERT INTO claim_coverage(claim_id, policy_id, coverage_id, claimed_amount)
SELECT c.claim_id, c.policy_id, c.coverage_id,
       LEAST(pc.insured_amount, GREATEST(100000, round(pc.insured_amount * c.est_frac, -3)))
FROM _cs c JOIN policy_coverage pc ON pc.policy_id = c.policy_id AND pc.coverage_id = c.coverage_id;



INSERT INTO claim_coverage(claim_id, policy_id, coverage_id, claimed_amount)
SELECT c.claim_id, c.policy_id, 1, round((1000000 + random() * 12000000)::NUMERIC , -3)
FROM _cs c JOIN policy_coverage pc ON pc.policy_id = c.policy_id AND pc.coverage_id = 1
WHERE c.coverage_id IN (2,4) AND c.claim_type_id = 1 AND random() < 0.3;

INSERT INTO claim_coverage(claim_id, policy_id, coverage_id, claimed_amount)
SELECT c.claim_id, c.policy_id, 8, round((pc.insured_amount * (0.2 + random() * 0.8))::NUMERIC , -3)
FROM _cs c JOIN policy_coverage pc ON pc.policy_id = c.policy_id AND pc.coverage_id = 8
WHERE c.coverage_id IN (2,3,4) AND random() < 0.3;

-- status history
INSERT INTO claim_status_history(claim_id, status_id, changed_at, adjuster_id)
SELECT claim_id, 1, reported_at, NULL FROM claim
UNION ALL SELECT claim_id, 2, reported_at + (1 + claim_id % 2) * interval '1 day', adjuster_id
          FROM claim WHERE status_id >= 2
UNION ALL SELECT claim_id, CASE status_id WHEN 4 THEN 4 ELSE 3 END,
                 reported_at + (8 + claim_id % 5) * interval '1 day', adjuster_id
          FROM claim WHERE status_id IN (3,4,5)
UNION ALL SELECT claim_id, 5, reported_at + (20 + claim_id % 8) * interval '1 day', adjuster_id
          FROM claim WHERE status_id = 5;


-- third parties (ring claims use a pool of 15 recurring third parties)
INSERT INTO claim_third_party(claim_id, full_name, document_number, phone, plate, has_injuries, estimated_damage)
SELECT c.claim_id,
       util_pick(ARRAY['Hugo','Gloria','Raul','Erika','Nelson','Claudia','Wilson','Yolanda']) || ' ' ||
       util_pick(ARRAY['Barrera','Ospina','Cortes','Mora','Pinzon','Duarte','Cruz','Franco']),
       (20000000 + floor(random() * 79999999))::bigint::text,
       '3' || lpad(floor(random() * 1000000000)::bigint::text, 9, '0'),
       chr(65 + floor(random() * 26)::int) || chr(65 + floor(random() * 26)::int) || chr(65 + floor(random() * 26)::int)
         || lpad(floor(random() * 1000)::int::text, 3, '0'),
       random() < 0.12,
       round((1000000 + random() * 29000000)::numeric, -3)
FROM _cs c
WHERE c.profile IS DISTINCT FROM 'RING'
  AND (c.claim_type_id = 5 OR (c.claim_type_id = 1 AND random() < 0.55));


INSERT INTO claim_third_party(claim_id, full_name, document_number, phone, plate, has_injuries, estimated_damage)
SELECT c.claim_id,
       (ARRAY['Hugo','Gloria','Raul','Erika','Nelson','Claudia','Wilson','Yolanda','Ivan','Mery','Dario','Lucia','Fabio','Rosa','Omar'])[i.idx]
         || ' ' ||
       (ARRAY['Barrera','Ospina','Cortes','Mora','Pinzon','Duarte','Cruz','Franco','Mesa','Pava','Neira','Bonilla','Rueda','Giraldo','Lara'])[i.idx],
       '99' || lpad(i.idx::text, 6, '0'),
       '3009990' || lpad(i.idx::text, 3, '0'),         -- same numbers as ring customers' phones
       'RNG' || lpad(i.idx::text, 3, '0'),
       random() < 0.35,
       round((3000000 + random() * 25000000)::numeric, -3)
FROM _cs c
CROSS JOIN LATERAL (SELECT 1 + c.claim_id % 15 AS idx) i
WHERE c.profile = 'RING';


-- repair orders (workshop invoices)
INSERT INTO repair_order(claim_id, workshop_id, opened_date, closed_date, labor_cost)
SELECT x.claim_id, x.workshop_id, x.opened,
       CASE WHEN x.opened + 4 + (x.claim_id % 20) <= CURRENT_DATE THEN x.opened + 4 + (x.claim_id % 20) END,
       round(x.claimed * 0.35 * CASE WHEN x.workshop_id <= 4 THEN 1.9 ELSE 1 END, -3)
FROM (SELECT c.claim_id, c.workshop_id, cl.reported_at::date + 2 + (c.claim_id % 5) AS opened, cc.claimed_amount AS claimed
      FROM _cs c
      JOIN claim cl ON cl.claim_id = c.claim_id
      JOIN claim_coverage cc ON cc.claim_id = c.claim_id AND cc.coverage_id = c.coverage_id
      WHERE c.workshop_id IS NOT NULL) x
WHERE x.opened <= CURRENT_DATE
ORDER BY x.claim_id;

INSERT INTO repair_order_item(repair_order_id, part_id, quantity, unit_price)
SELECT ro.repair_order_id,
       pt.part_id,
       1 + floor(random() * 3)::int,
       round((
               pt.unit_cost
               * LEAST(2.5, GREATEST(0.6, pol.vehicle_agreed_value / 60000000.0))
               * (0.95 + random() * 0.2)
               * CASE WHEN ro.workshop_id <= 4 THEN 1.6 + random() * 0.7 ELSE 1 END
           )::numeric,-2)
FROM repair_order ro
JOIN claim cl ON cl.claim_id = ro.claim_id
JOIN policy pol ON pol.policy_id = cl.policy_id
CROSS JOIN LATERAL generate_series(1, 2 + ro.repair_order_id % 5) n
JOIN part pt ON pt.part_id = 1 + ((ro.repair_order_id * 7 + n * 5) % 24);

-- the claimed amount of repaired claims follows the workshop invoice
UPDATE claim_coverage cc
SET claimed_amount = LEAST(pc.insured_amount, r.total)
FROM (SELECT ro.claim_id, ro.labor_cost + COALESCE(SUM(i.quantity * i.unit_price), 0) AS total
      FROM repair_order ro LEFT JOIN repair_order_item i USING (repair_order_id)
      GROUP BY ro.claim_id, ro.repair_order_id, ro.labor_cost) r
JOIN claim cl ON cl.claim_id = r.claim_id
JOIN policy_coverage pc ON pc.policy_id = cl.policy_id
WHERE cc.claim_id = r.claim_id AND cc.policy_id = cl.policy_id
  AND pc.coverage_id = cc.coverage_id AND cc.coverage_id IN (2,4);

-- approved amounts
UPDATE claim_coverage cc
SET approved_amount = CASE WHEN cl.status_id = 4 THEN 0
                           WHEN cl.status_id IN (1,2) THEN NULL
                           ELSE GREATEST(0, round((cc.claimed_amount * (0.75 + random() * 0.25) - pc.deductible)::NUMERIC , -2)) END
FROM claim cl, policy_coverage pc
WHERE cl.claim_id = cc.claim_id AND pc.policy_id = cc.policy_id AND pc.coverage_id = cc.coverage_id;

UPDATE claim cl
SET total_claimed = t.c, total_approved = t.a
FROM (SELECT claim_id, SUM(claimed_amount) AS c, SUM(approved_amount) AS a
      FROM claim_coverage GROUP BY claim_id) t
WHERE t.claim_id = cl.claim_id;

-- payments to workshops / third parties / customers
INSERT INTO claim_payment(claim_id, coverage_id, payee_type, workshop_id, paid_at, amount, method_id)
SELECT cc.claim_id, cc.coverage_id,
       CASE WHEN ro.workshop_id IS NOT NULL AND cc.coverage_id IN (2,4) THEN 'WORKSHOP'
            WHEN cc.coverage_id = 1 THEN 'THIRD_PARTY' ELSE 'CUSTOMER' END,
       CASE WHEN cc.coverage_id IN (2,4) THEN ro.workshop_id END,
       (cl.reported_at + (20 + cl.claim_id % 8) * interval '1 day')::date,
       cc.approved_amount,
       1 + floor(random() * 5)::int
FROM claim_coverage cc
JOIN claim cl ON cl.claim_id = cc.claim_id
LEFT JOIN repair_order ro ON ro.claim_id = cc.claim_id
WHERE cl.status_id = 5 AND cc.approved_amount > 0;

-- endorsements: random ones + "coverage added right before the theft" for EARLY_THEFT
INSERT INTO policy_endorsement(policy_id, endorsement_date, endorsement_type, premium_delta, description)
SELECT p.policy_id,
       p.start_date + 1 + floor(random() * (p.last_day - p.start_date))::int,
       util_pick(ARRAY['ADD_COVERAGE','CHANGE_PLATE','CHANGE_DRIVER','UPDATE_VALUE','ADDRESS_CHANGE']),
       round(((random() - 0.3) * 500000)::numeric, -2),
       'Mid-term change requested by customer'
FROM _pol p
WHERE p.last_day - p.start_date >= 5 AND random() < 0.10;

INSERT INTO policy_endorsement(policy_id, endorsement_date, endorsement_type, premium_delta, description)
SELECT c.policy_id, GREATEST(p.start_date, c.claim_date - 1 - (c.claim_id % 5)), 'ADD_COVERAGE',
       round((200000 + random() * 600000)::numeric, -2), 'Coverage added shortly before loss'
FROM _cs c JOIN policy p ON p.policy_id = c.policy_id
WHERE c.profile = 'EARLY_THEFT' AND random() < 0.5;

-- fraud investigations (the only "labels": a subset of claims gets investigated)
INSERT INTO fraud_investigation(claim_id, investigator_id, trigger_reason, opened_date, closed_date, outcome, estimated_loss)
SELECT x.claim_id, 17 + (x.claim_id % 4),
       CASE WHEN x.profile = 'EARLY_THEFT' THEN 'EARLY_CLAIM'
            WHEN x.profile = 'RING'        THEN 'THIRD_PARTY_LINK'
            WHEN x.profile = 'SERIAL'      THEN 'MULTIPLE_CLAIMS'
            WHEN x.profile = 'INFLATED'    THEN 'HIGH_AMOUNT'
            WHEN x.profile = 'LAPSE'       THEN 'PRE_CANCELLATION_CLAIM'
            WHEN x.workshop_id <= 4        THEN 'WORKSHOP_ALERT'
            ELSE 'RANDOM_AUDIT' END,
       x.opened,
       CASE WHEN x.opened + 15 + (x.claim_id % 30) <= CURRENT_DATE THEN x.opened + 15 + (x.claim_id % 30) END,
       CASE WHEN x.opened + 15 + (x.claim_id % 30) > CURRENT_DATE THEN 'OPEN'
            WHEN x.profile IS NOT NULL OR x.workshop_id <= 4 THEN
                 CASE WHEN x.r < 0.65 THEN 'CONFIRMED_FRAUD' WHEN x.r < 0.80 THEN 'INCONCLUSIVE' ELSE 'NOT_FRAUD' END
            ELSE CASE WHEN x.r < 0.05 THEN 'CONFIRMED_FRAUD' WHEN x.r < 0.10 THEN 'INCONCLUSIVE' ELSE 'NOT_FRAUD' END
       END,
       NULL
FROM (SELECT c.claim_id, c.profile, c.workshop_id, cl.reported_at::date + 3 + (c.claim_id % 7) AS opened, random() AS r
      FROM _cs c JOIN claim cl ON cl.claim_id = c.claim_id
      WHERE (c.profile IS NOT NULL AND random() < 0.40)
         OR (c.workshop_id <= 4 AND random() < 0.30)
         OR random() < 0.015) x
WHERE x.opened <= CURRENT_DATE;

UPDATE fraud_investigation fi
SET estimated_loss = CASE WHEN fi.outcome = 'CONFIRMED_FRAUD' THEN cl.total_claimed
                          WHEN fi.outcome = 'OPEN' THEN NULL ELSE 0 END
FROM claim cl WHERE cl.claim_id = fi.claim_id;

-- =====================================================================
-- 15. INDEXES (typical for an OLTP system + useful for heavy queries)
-- =====================================================================
CREATE INDEX ix_customer_phone       ON customer(phone);
CREATE INDEX ix_customer_referred    ON customer(referred_by_customer_id);
CREATE INDEX ix_custaddr_address     ON customer_address(address_id);
CREATE INDEX ix_vehicle_model        ON vehicle(model_id);
CREATE INDEX ix_ownership_vehicle    ON vehicle_ownership(vehicle_id, owned_from);
CREATE INDEX ix_ownership_customer   ON vehicle_ownership(customer_id);
CREATE INDEX ix_policy_customer      ON policy(customer_id);
CREATE INDEX ix_policy_vehicle       ON policy(vehicle_id);
CREATE INDEX ix_policy_dates         ON policy(start_date, end_date);
CREATE INDEX ix_policy_status        ON policy(status_id);
CREATE INDEX ix_policy_renewed       ON policy(renewed_from_policy_id);
CREATE INDEX ix_policy_driver_driver ON policy_driver(driver_id);
CREATE INDEX ix_invoice_policy       ON invoice(policy_id);
CREATE INDEX ix_invoice_due          ON invoice(due_date, status);
CREATE INDEX ix_payment_invoice      ON payment(invoice_id);
CREATE INDEX ix_claim_policy         ON claim(policy_id);
CREATE INDEX ix_claim_occurred       ON claim(occurred_at);
CREATE INDEX ix_claim_driver         ON claim(driver_id);
CREATE INDEX ix_claim_status         ON claim(status_id);
CREATE INDEX ix_claimcov_coverage    ON claim_coverage(policy_id, coverage_id);
CREATE INDEX ix_third_doc            ON claim_third_party(document_number);
CREATE INDEX ix_third_phone          ON claim_third_party(phone);
CREATE INDEX ix_third_plate          ON claim_third_party(plate);
CREATE INDEX ix_repair_claim         ON repair_order(claim_id);
CREATE INDEX ix_repair_workshop      ON repair_order(workshop_id);
CREATE INDEX ix_claimpay_claim       ON claim_payment(claim_id);
CREATE INDEX ix_fraud_claim          ON fraud_investigation(claim_id);
CREATE INDEX ix_violation_driver     ON traffic_violation(driver_id);

-- =====================================================================
-- 16. CORTEX AI LAYER  (free text + new columns + knowledge base + answer key)
-- ---------------------------------------------------------------------
-- Runs AFTER all base data and indexes, so the original tables keep the
-- same rows as version 1 (same seed, same sequence of random() calls).
-- Everything is synthetic. Fictional insurer: "Ceiba Seguros".
--
-- New columns .......... customer (language, contact, NPS), claim (FNOL channel,
--                        weather, road, injuries, witnesses, photos, dashcam, telematics)
-- New free-text tables . claim_narrative, adjuster_note, customer_feedback,
--                        call_transcript, policy_annotation, complaint_pqrs
-- Knowledge base ....... knowledge_document (for Cortex Search / RAG / agent)
-- Answer key ........... ai_eval_label (keep OUT of Bronze/agent context; use it
--                        only to measure accuracy of AI_CLASSIFY, sentiment, etc.)
--
-- Token control: edit _ai_cfg below (about 200 rows per text table by default).
-- Realism knob: es_share = share of customers whose language is Spanish.
-- =====================================================================
SELECT setseed(0.77);

DROP TABLE IF EXISTS _ai_cfg;
CREATE TEMP TABLE _ai_cfg AS
SELECT 0.40::numeric AS es_share,
       200 AS n_claim_texts,      -- claim narratives and adjuster notes (same claims)
       150 AS n_feedback,
       120 AS n_calls,
       200 AS n_annotations,
       60  AS n_pqrs;

-- ---------------------------------------------------------------------
-- 16.1 Text-generation helpers (dropped at the end)
-- ---------------------------------------------------------------------
CREATE FUNCTION ai_fill(t text, car text, city text, ts timestamp, wk text,
                        days int DEFAULT NULL, amt numeric DEFAULT NULL) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
SELECT replace(replace(replace(replace(replace(replace(t,
         '{car}',      COALESCE(car,  'the vehicle')),
         '{city}',     COALESCE(city, 'the city')),
         '{time}',     COALESCE(to_char(ts, 'HH24:MI'), '')),
         '{workshop}', COALESCE(wk,   'a workshop')),
         '{days}',     COALESCE(days::text, '')),
         '{amount}',   COALESCE(to_char(amt, 'FM999,999,999,999'), ''))
$$;

-- first part of the claim narrative (what happened), by claim type
CREATE FUNCTION ai_claim_opener(ctype int, lang text, prof text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE
  WHEN prof = 'EARLY_THEFT' AND lang = 'EN' THEN util_pick(ARRAY[
    'My {car} disappeared from the place where I normally park it in {city}. I think it happened around {time} but I did not hear anything and there were no cameras nearby.',
    'I went out in the morning and my {car} was gone from the street in {city}. I do not know exactly when it was taken.'])
  WHEN prof = 'EARLY_THEFT' THEN util_pick(ARRAY[
    'Mi {car} desapareció del sitio donde lo parqueo normalmente en {city}. Creo que fue como a las {time}, pero no escuché nada y no había cámaras cerca.',
    'Salí en la mañana y mi {car} ya no estaba en la calle en {city}. No sé exactamente a qué hora se lo llevaron.'])
  WHEN lang = 'EN' THEN
    CASE ctype
      WHEN 1 THEN util_pick(ARRAY[
        'I was driving my {car} in {city} around {time} when the vehicle ahead braked suddenly and I could not stop in time. The front bumper and the hood are damaged.',
        'Another vehicle hit the rear of my {car} at a traffic light in {city} at about {time}. The trunk lid will not close and the rear lights are broken.',
        'While changing lanes in {city} at {time}, a motorcycle clipped the side of my {car}. There are dents on the left door and the mirror is gone.'])
      WHEN 2 THEN util_pick(ARRAY[
        'My {car} was stolen from the parking area where I always leave it in {city}. I noticed it was gone at around {time}.',
        'Two armed men forced me out of my {car} in {city} at about {time} and drove away. I was not injured but I am very shaken.',
        'I parked my {car} at a shopping center in {city} and when I came back it was no longer there.'])
      WHEN 3 THEN util_pick(ARRAY[
        'A stone thrown up by a truck on the road near {city} cracked the windshield of my {car} at about {time}. The crack keeps growing across the driver side.',
        'The rear window of my {car} shattered while it was parked in {city}. I did not see what caused it.'])
      WHEN 4 THEN util_pick(ARRAY[
        'Smoke started coming from the engine of my {car} in {city} around {time}. I stopped and got out just before flames appeared. The fire brigade arrived about twenty minutes later.',
        'My {car} caught fire in a parking lot in {city}. The fire seems to have started under the dashboard.'])
      WHEN 5 THEN util_pick(ARRAY[
        'I reversed my {car} in {city} at about {time} and hit a parked vehicle. The owner was nearby and we exchanged details.',
        'My {car} slid on the wet road in {city} and hit a fence and the front of a small shop. The shop owner is asking for compensation.',
        'At an intersection in {city} around {time} my {car} struck another car that was crossing. The other driver says his neck hurts.'])
      WHEN 6 THEN util_pick(ARRAY[
        'When I came back to my {car} in {city} I found the body scratched along both sides and two tires slashed.',
        'Someone broke the side mirror and kicked in the door of my {car} while it was parked overnight in {city}.'])
      WHEN 7 THEN util_pick(ARRAY[
        'A heavy hailstorm hit {city} around {time} and left dozens of dents on the roof and hood of my {car}.',
        'Flooding in {city} after a strong storm reached the doors of my {car}. Water got into the engine bay and the cabin.'])
      WHEN 8 THEN util_pick(ARRAY[
        'I was involved in a collision in {city} at about {time}. My passenger and I were taken to a clinic with neck and back pain.',
        'After a crash in {city} around {time}, the driver of the other vehicle and I both needed medical attention. I have the clinic reports.'])
    END
  ELSE
    CASE ctype
      WHEN 1 THEN util_pick(ARRAY[
        'Iba conduciendo mi {car} por {city} a las {time} cuando el carro de adelante frenó de repente y no alcancé a frenar. Quedaron dañados el parachoques delantero y el capó.',
        'Me chocaron por detrás en un semáforo en {city} a eso de las {time}. El baúl no cierra y se dañaron las luces traseras.'])
      WHEN 2 THEN util_pick(ARRAY[
        'Me robaron mi {car} del parqueadero donde siempre lo dejo en {city}. Me di cuenta como a las {time}.',
        'Dos hombres armados me bajaron de mi {car} en {city} a eso de las {time} y se llevaron el carro. Gracias a Dios no me hicieron daño.'])
      WHEN 3 THEN 'Una piedra que lanzó un camión en la vía cerca de {city} me partió el panorámico del {car}. La grieta sigue creciendo.'
      WHEN 4 THEN 'Del motor de mi {car} empezó a salir humo en {city} y alcancé a bajarme antes de que se prendiera en llamas. Los bomberos llegaron a los veinte minutos.'
      WHEN 5 THEN util_pick(ARRAY[
        'Al retroceder en {city} golpeé un carro parqueado. El dueño estaba cerca y alcanzamos a intercambiar datos.',
        'En una intersección de {city} mi {car} golpeó a otro carro que estaba cruzando. El otro conductor dice que le duele el cuello.'])
      WHEN 6 THEN 'Al volver a mi {car} en {city} encontré la carrocería rayada por ambos lados y dos llantas pinchadas.'
      WHEN 7 THEN 'Cayó una granizada muy fuerte en {city} y dejó el techo y el capó de mi {car} llenos de abolladuras.'
      WHEN 8 THEN 'Tuve un choque en {city} a las {time}. Mi acompañante y yo fuimos llevados a una clínica con dolor de cuello y espalda.'
    END
END
$$;

-- second part of the narrative: documents, tone and (hidden) red flags
CREATE FUNCTION ai_claim_closer(ctype int, lang text, prof text, has_police boolean, noisy boolean) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE
  WHEN prof = 'EARLY_THEFT' THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'I do not remember exactly which street I parked on. I have not filed a police report yet because I was traveling. I need the payment as soon as possible because I depend on the car for work.',
      'There were no cameras nearby and I have no photos of the car. I did not report it to the police yet. Please process the payment quickly.',
      'I left the spare key inside the car. I will file the police report when I have time. I would like to know when I will receive the compensation.'])
    ELSE util_pick(ARRAY[
      'No recuerdo exactamente en qué calle lo dejé y todavía no he puesto el denuncio porque estaba de viaje. Necesito el pago lo antes posible porque dependo del carro para trabajar.',
      'No hay cámaras cerca y no tengo fotos del carro. Aún no he ido a la policía. Por favor procesen el pago rápido.']) END
  WHEN prof = 'RING' AND ctype IN (1,5) THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'The other driver was extremely cooperative, gave me his phone number immediately and suggested we settle quickly at {workshop}.',
      'The other party knew the process very well and recommended {workshop} to repair everything fast without more paperwork.'])
    ELSE 'El otro conductor fue muy colaborador, me dio su celular enseguida y me recomendó el taller {workshop} para arreglar todo rápido y sin tanto papeleo.' END
  WHEN prof = 'SERIAL' THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'It is only minor damage again, but I would like it covered. This is the third small incident this year.',
      'Just a small scratch, nothing serious. I am sending the quote for the repair.'])
    ELSE 'Es un daño menor otra vez, pero quisiera que lo cubran. Es el tercer incidente pequeño este año.' END
  WHEN prof = 'INFLATED' THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'The damage is severe. {workshop} told me the car is practically destroyed and I need the full insured amount.',
      'I have no photos from the scene but the workshop estimate is attached. I need this resolved urgently.'])
    ELSE 'El daño es grave. En {workshop} me dijeron que el carro quedó prácticamente destruido y necesito el valor asegurado completo.' END
  WHEN prof = 'LAPSE' THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'The accident happened several days ago but I could not report it earlier. My latest installment is pending.',
      'I know my payment is overdue, but I would like the claim processed before the policy is cancelled.'])
    ELSE 'El accidente fue hace varios días pero no pude reportarlo antes. Tengo una cuota pendiente y quisiera que lo procesen antes de que cancelen la póliza.' END
  WHEN noisy THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'I could only report this a few days later because I was out of town for work, and I did not file a police report.',
      'I am sorry for the delay in reporting, I was traveling. I do not have a police report yet.'])
    ELSE 'Estaba fuera de la ciudad por trabajo y por eso reporto tarde. Todavía no tengo denuncio.' END
  WHEN has_police THEN CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'The police attended and I have the report number. I am attaching photos of the damage.',
      'I filed the police report the same day and took photos at the scene.',
      'I exchanged details with the other party and filed a police report. Please let me know the next steps.'])
    ELSE util_pick(ARRAY[
      'Ya tengo el número del denuncio y adjunto las fotos del daño.',
      'Puse el denuncio el mismo día y tomé fotos en el lugar.']) END
  ELSE CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
      'I took photos of the damage and I am attaching the repair estimate from {workshop}.',
      'Nobody was hurt. Please let me know the next steps.',
      'I can send more photos if needed.'])
    ELSE util_pick(ARRAY[
      'Adjunto fotos del daño y el presupuesto de {workshop}.',
      'Nadie resultó herido. Quedo atento a los siguientes pasos.']) END
END
$$;

-- adjuster / investigator notes (internal notes are written in English with some Spanish terms)
CREATE FUNCTION ai_note_text(ntype text, trig text, outcome text, denial text, susp boolean) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE ntype
  WHEN 'SIU_OBSERVATION' THEN
    CASE trig
      WHEN 'EARLY_CLAIM' THEN util_pick(ARRAY[
        'Policy had been in force for only {days} days when the loss was reported. Theft coverage was added shortly before the event. The insured gave inconsistent answers about where the vehicle was parked and no denuncio was filed. Total claimed COP {amount}.',
        'Loss reported {days} days after inception, no police report and no photos. Insured is pushing for a fast payment. Total claimed COP {amount}.'])
      WHEN 'THIRD_PARTY_LINK' THEN util_pick(ARRAY[
        'Third party phone number matches other policyholders in our portfolio. The other driver recommended {workshop}. Possible staged collision; requesting link analysis on phones and plates.',
        'The same third party name and plate appear in several unrelated claims. Insured and third party were unusually friendly at the inspection. Requesting link analysis.'])
      WHEN 'MULTIPLE_CLAIMS' THEN util_pick(ARRAY[
        'Insured has filed several small claims during the policy year, all with minor damage and similar amounts. Pattern suggests deliberate claim splitting. Requesting a full claim history review.',
        'Fourth small claim this year for the same customer. Damage descriptions are generic and photos are low quality. Requesting review of previous files.'])
      WHEN 'HIGH_AMOUNT' THEN util_pick(ARRAY[
        'Claimed amount of COP {amount} is close to the insured value. No photos at the scene and no denuncio. The estimate from {workshop} looks inflated against comparable repairs.',
        'Total claimed COP {amount}. Narrative says the car is destroyed but the inspection photos show moderate damage. Requesting an independent appraisal.'])
      WHEN 'PRE_CANCELLATION_CLAIM' THEN 'Claim filed only days before the cancellation for non-payment. The premium was overdue at the time of the loss. Need to confirm the loss date against the cancellation notice.'
      WHEN 'WORKSHOP_ALERT' THEN '{workshop} is on the workshop watchlist. The parts invoice is about double the market reference and the labor hours do not match the damage described. Requesting an itemized invoice and photos of the replaced parts.'
      WHEN 'RANDOM_AUDIT' THEN 'Routine audit of a random sample. File reviewed end to end; documents are complete and consistent with the narrative.'
      ELSE 'Case opened for review.'
    END ||
    CASE outcome
      WHEN 'CONFIRMED_FRAUD' THEN ' Conclusion: fraud confirmed. Recommend denial and referral to legal.'
      WHEN 'NOT_FRAUD'       THEN ' Conclusion: explanations verified, no irregularities. Proceed with settlement.'
      WHEN 'INCONCLUSIVE'    THEN ' Conclusion: evidence is insufficient. Keep the customer under monitoring.'
      ELSE ' Investigation still in progress.'
    END
  WHEN 'INSPECTION' THEN
    CASE WHEN susp THEN util_pick(ARRAY[
        'Inspected the {car}. The estimate from {workshop} is well above comparable repairs for the same model. Asked for an itemized parts invoice.',
        'Visited {workshop}. Labor hours look excessive for the damage on the {car}. Requested photos of the replaced parts.'])
    ELSE util_pick(ARRAY[
        'Inspected the {car} in {city}. Damage is consistent with the reported loss. The repair estimate appears reasonable.',
        'Inspected the vehicle. Impact points do not fully match the narrative of the insured. Requested additional photos and the denuncio.',
        'Inspection completed. Damage limited to the front end. Parts have been ordered and the workshop expects five working days.'])
    END
  WHEN 'PHONE_FOLLOWUP' THEN util_pick(ARRAY[
    'Called the policyholder. Customer was cooperative and confirmed the version of events. Documents promised within 48 hours.',
    'Called twice, no answer. Left a WhatsApp message asking for the repair quote and the denuncio.',
    'Customer is upset about the delay and threatened to file a formal complaint. Escalated to the supervisor.',
    'Customer asked whether the rental car is included in the plan. Explained the coverage and sent the summary by email.'])
  WHEN 'SETTLEMENT' THEN util_pick(ARRAY[
    'Claim settled. Payment released to the workshop after deducting the deductible. Customer notified by WhatsApp.',
    'Total claimed COP {amount}. Payment made after the signed release. File closed.',
    'Settled after negotiation. The customer accepted the offer after a second review of the estimate.'])
  WHEN 'DENIAL_RATIONALE' THEN
    CASE denial
      WHEN 'COVERAGE_NOT_CONTRACTED' THEN 'Claim rejected. The policy does not include the coverage required for this type of loss. Customer informed by letter and by phone.'
      WHEN 'POLICY_LAPSED' THEN 'Claim rejected. The policy was suspended for non-payment on the date of the loss and the grace period had expired.'
      WHEN 'EXCLUSION_APPLIES' THEN 'Claim rejected under the general exclusions of the policy wording. Customer informed of the right to appeal.'
      WHEN 'LATE_REPORTING' THEN 'Claim rejected. The loss was reported well beyond the contractual deadline and the delay prevented a proper inspection.'
      ELSE 'Claim rejected. Customer did not provide the denuncio, the repair estimate or the requested photos after three reminders.'
    END
END
$$;

-- customer feedback building blocks
CREATE FUNCTION ai_fb_piece(pol text, topic text, lang text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
SELECT CASE WHEN lang = 'EN' THEN
  CASE pol || ':' || topic
    WHEN 'POS:CLAIM_SPEED'       THEN 'The claim was resolved in less than two weeks, much faster than I expected.'
    WHEN 'POS:COMMUNICATION'     THEN 'I received clear updates by WhatsApp at every stage of the claim.'
    WHEN 'POS:WORKSHOP'          THEN 'The partner workshop returned my car looking like new and ahead of schedule.'
    WHEN 'POS:SETTLEMENT_AMOUNT' THEN 'The settlement covered the full repair cost and I only paid the deductible.'
    WHEN 'POS:PRICE'             THEN 'For the coverage I get, the premium is very competitive compared with other insurers.'
    WHEN 'POS:AGENT'             THEN 'My agent was available all the time and explained every step patiently.'
    WHEN 'NEG:CLAIM_SPEED'       THEN 'It took more than six weeks to get a decision and nobody could tell me why.'
    WHEN 'NEG:COMMUNICATION'     THEN 'I had to call five times to find out the status and nobody ever called me back.'
    WHEN 'NEG:WORKSHOP'          THEN 'The workshop kept the car for a month and the paint does not match.'
    WHEN 'NEG:SETTLEMENT_AMOUNT' THEN 'They approved far less than the repair estimate and the explanation was confusing.'
    WHEN 'NEG:PRICE'             THEN 'My renewal premium went up almost 30 percent even though the accident was not my fault.'
    WHEN 'NEG:AGENT'             THEN 'My agent stopped answering as soon as the claim was opened.'
  END
ELSE
  CASE pol || ':' || topic
    WHEN 'POS:CLAIM_SPEED'       THEN 'El siniestro se resolvió en menos de dos semanas, mucho más rápido de lo que esperaba.'
    WHEN 'POS:COMMUNICATION'     THEN 'Recibí actualizaciones claras por WhatsApp en cada etapa del reclamo.'
    WHEN 'POS:WORKSHOP'          THEN 'El taller aliado me entregó el carro como nuevo y antes de la fecha prometida.'
    WHEN 'POS:SETTLEMENT_AMOUNT' THEN 'La indemnización cubrió todo el costo de la reparación y solo pagué el deducible.'
    WHEN 'POS:PRICE'             THEN 'Por la cobertura que tengo, la prima es muy competitiva frente a otras aseguradoras.'
    WHEN 'POS:AGENT'             THEN 'Mi asesor estuvo siempre disponible y me explicó cada paso con paciencia.'
    WHEN 'NEG:CLAIM_SPEED'       THEN 'Se demoraron más de seis semanas en dar una respuesta y nadie me supo explicar por qué.'
    WHEN 'NEG:COMMUNICATION'     THEN 'Tuve que llamar cinco veces para saber cómo iba el caso y nunca me devolvieron la llamada.'
    WHEN 'NEG:WORKSHOP'          THEN 'El taller se quedó un mes con el carro y la pintura no quedó del mismo color.'
    WHEN 'NEG:SETTLEMENT_AMOUNT' THEN 'Aprobaron mucho menos que el presupuesto de reparación y la explicación fue confusa.'
    WHEN 'NEG:PRICE'             THEN 'La prima de renovación subió casi un 30 por ciento aunque el accidente no fue culpa mía.'
    WHEN 'NEG:AGENT'             THEN 'Mi asesor dejó de contestar apenas se abrió el siniestro.'
  END
END
$$;

CREATE FUNCTION ai_fb_neutral(lang text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
  'The process was okay. Nothing special and nothing terrible.',
  'The claim was paid, although I expected more information along the way.',
  'It took the time it had to take. I have no strong opinion either way.'])
ELSE util_pick(ARRAY[
  'El proceso estuvo bien, ni bueno ni malo.',
  'Me pagaron el siniestro, aunque esperaba más información durante el proceso.']) END
$$;

CREATE FUNCTION ai_fb_sarcasm(lang text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE WHEN lang = 'EN' THEN util_pick(ARRAY[
  'Wonderful service: it only took three weeks to get a simple phone call back. Truly impressive.',
  'Thanks for the great surprise of a rejected claim after paying my premium on time for five years.',
  'Great job. I now know the exact hold music of your call center by heart.'])
ELSE util_pick(ARRAY[
  'Excelente servicio, solo tardaron un mes en contestarme una llamada. Muy impresionante.',
  'Gracias por la gran sorpresa de rechazarme el siniestro después de pagar puntual cinco años.']) END
$$;

CREATE FUNCTION ai_fb_connector(lang text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE WHEN lang = 'EN' THEN util_pick(ARRAY['However,','But','On the other hand,'])
            ELSE util_pick(ARRAY['Sin embargo,','Pero','Por otro lado,']) END
$$;

CREATE FUNCTION ai_feedback_text(sent text, topic text, topic2 text, lang text, sarcastic boolean) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE
  WHEN sent = 'POSITIVE' THEN ai_fb_piece('POS', topic, lang)
  WHEN sent = 'NEGATIVE' AND sarcastic THEN ai_fb_sarcasm(lang)
  WHEN sent = 'NEGATIVE' THEN ai_fb_piece('NEG', topic, lang)
  WHEN sent = 'MIXED' THEN ai_fb_piece('POS', topic, lang) || ' ' || ai_fb_connector(lang) || ' ' || ai_fb_piece('NEG', topic2, lang)
  ELSE ai_fb_neutral(lang)
END
$$;

-- call-center transcripts
CREATE FUNCTION ai_call_text(intent text, lang text, mood text, cname text, doc text, phone text, claim text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT replace(replace(replace(replace(b.t,
         '{name}',  COALESCE(cname, '')),
         '{doc}',   COALESCE(doc, '')),
         '{phone}', COALESCE(phone, '')),
         '{claim}', COALESCE(claim, 'my claim'))
FROM (SELECT
  CASE WHEN lang = 'EN' THEN
    E'AGENT: Thank you for calling Ceiba Seguros, my name is Marcela. How can I help you today?\n' ||
    CASE intent
      WHEN 'CLAIM_STATUS' THEN
        E'CUSTOMER: Hi, I am calling about my claim {claim}. I would like to know the status.\nAGENT: Of course. For security, can you confirm your document number and the phone number on the policy?\nCUSTOMER: Sure, my document is {doc} and my phone is {phone}.\nAGENT: Thank you, {name}. Your claim is still under review. The adjuster is waiting for the repair estimate from the workshop.'
      WHEN 'REPORT_CLAIM' THEN
        E'CUSTOMER: I just had an accident and I need to report it.\nAGENT: I am sorry to hear that. Is everyone safe? Do you need an ambulance?\nCUSTOMER: Everyone is fine. My car has damage on the front and the other driver already left.\nAGENT: Understood. Can you confirm your document number so I can open the claim?\nCUSTOMER: It is {doc}. You can reach me at {phone}.\nAGENT: Thank you, {name}. I opened the report and an adjuster will contact you within 24 hours.'
      WHEN 'PAYMENT_ISSUE' THEN
        E'CUSTOMER: Hello, I was charged twice for my last installment. My bank shows two debits.\nAGENT: I can check that. Can you confirm your document number?\nCUSTOMER: Yes, it is {doc}.\nAGENT: Thank you, {name}. I can see two payments on the same date. I will request a refund of the duplicate, which usually takes up to ten business days.'
      WHEN 'CANCEL_POLICY' THEN
        E'CUSTOMER: I want to cancel my policy. I sold the car last week.\nAGENT: I understand. Can you confirm your document number?\nCUSTOMER: It is {doc}.\nAGENT: Thank you, {name}. I can process the cancellation as vehicle sold and you will receive a prorated refund. Before I do that, would you like to keep the policy for your next vehicle?\nCUSTOMER: No, thanks, just cancel it.'
      WHEN 'COVERAGE_QUESTION' THEN
        E'CUSTOMER: Quick question. Does my policy cover a rental car while mine is in the workshop?\nAGENT: Let me check. Can you confirm your document number?\nCUSTOMER: It is {doc}.\nAGENT: Thank you, {name}. Replacement vehicle coverage applies only to plans that include it, for up to 15 days per claim. I will send you the coverage summary of your plan by WhatsApp.'
      ELSE
        E'CUSTOMER: I am calling for the third time about my claim {claim}. Nobody gives me a straight answer.\nAGENT: I am sorry about that. Can you confirm your document number so I can review the notes?\nCUSTOMER: It is {doc}.\nAGENT: Thank you, {name}. I see the claim was assigned but the adjuster has not completed the inspection yet. I will escalate it to a supervisor today.'
    END ||
    CASE mood
      WHEN 'ANGRY'      THEN E'\nCUSTOMER: This is unacceptable. If this is not solved today I will file a formal complaint and move my policy to another insurer.'
      WHEN 'FRUSTRATED' THEN E'\nCUSTOMER: Honestly, I am tired of calling about this. I hope it gets solved this time.'
      ELSE                   E'\nCUSTOMER: Perfect, thank you for your help.'
    END
  ELSE
    E'AGENT: Gracias por comunicarse con Ceiba Seguros, habla Marcela. ¿En qué le puedo ayudar?\n' ||
    CASE intent
      WHEN 'CLAIM_STATUS' THEN
        E'CUSTOMER: Buenas, llamo por mi siniestro {claim}. Quisiera saber cómo va.\nAGENT: Claro que sí. Por seguridad, ¿me confirma su número de documento y el celular registrado en la póliza?\nCUSTOMER: Sí, mi documento es {doc} y mi celular es {phone}.\nAGENT: Gracias, {name}. Su siniestro sigue en revisión. El ajustador está esperando el presupuesto del taller.'
      WHEN 'REPORT_CLAIM' THEN
        E'CUSTOMER: Acabo de tener un accidente y necesito reportarlo.\nAGENT: Lamento escuchar eso. ¿Todos están bien? ¿Necesita una ambulancia?\nCUSTOMER: Todos estamos bien. El carro quedó dañado adelante y el otro conductor se fue.\nAGENT: Entiendo. ¿Me confirma su documento para abrir el siniestro?\nCUSTOMER: Es el {doc}. Me puede ubicar en el {phone}.\nAGENT: Gracias, {name}. Ya abrí el reporte y un ajustador lo contactará en las próximas 24 horas.'
      WHEN 'PAYMENT_ISSUE' THEN
        E'CUSTOMER: Hola, me cobraron dos veces la última cuota. En el banco aparecen dos débitos.\nAGENT: Con gusto lo reviso. ¿Me confirma su número de documento?\nCUSTOMER: Sí, es el {doc}.\nAGENT: Gracias, {name}. Veo dos pagos en la misma fecha. Voy a solicitar la devolución del cobro duplicado, que normalmente demora hasta diez días hábiles.'
      WHEN 'CANCEL_POLICY' THEN
        E'CUSTOMER: Quiero cancelar mi póliza. Vendí el carro la semana pasada.\nAGENT: Entiendo. ¿Me confirma su número de documento?\nCUSTOMER: Es el {doc}.\nAGENT: Gracias, {name}. Puedo tramitar la cancelación por venta del vehículo y recibirá la devolución proporcional. Antes de hacerlo, ¿desea dejar la póliza para su próximo vehículo?\nCUSTOMER: No, gracias, cancélela no más.'
      WHEN 'COVERAGE_QUESTION' THEN
        E'CUSTOMER: Una pregunta rápida. ¿Mi póliza cubre un carro de reemplazo mientras el mío está en el taller?\nAGENT: Déjeme revisar. ¿Me confirma su número de documento?\nCUSTOMER: Es el {doc}.\nAGENT: Gracias, {name}. El vehículo de reemplazo aplica solo en los planes que lo incluyen, hasta 15 días por siniestro. Le envío por WhatsApp el resumen de coberturas de su plan.'
      ELSE
        E'CUSTOMER: Es la tercera vez que llamo por mi siniestro {claim}. Nadie me da una respuesta clara.\nAGENT: Lamento lo ocurrido. ¿Me confirma su documento para revisar las notas?\nCUSTOMER: Es el {doc}.\nAGENT: Gracias, {name}. Veo que el caso fue asignado pero el ajustador aún no ha hecho la inspección. Lo voy a escalar hoy a un supervisor.'
    END ||
    CASE mood
      WHEN 'ANGRY'      THEN E'\nCUSTOMER: Esto es inaceptable. Si hoy no lo resuelven pongo una queja formal y me llevo mi póliza a otra aseguradora.'
      WHEN 'FRUSTRATED' THEN E'\nCUSTOMER: La verdad estoy cansado de llamar por esto. Espero que esta vez sí lo resuelvan.'
      ELSE                   E'\nCUSTOMER: Perfecto, muchas gracias por su ayuda.'
    END
  END AS t) b
$$;

-- short, messy agent notes on policies (typical input for AI_CLASSIFY)
CREATE FUNCTION ai_annotation_text(cat text, lang text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT CASE WHEN lang = 'EN' THEN
  CASE cat
    WHEN 'RENEWAL_RISK' THEN util_pick(ARRAY[
      'cust got a quote from a competitor about 20% cheaper, says will not renew unless we match. discount possible?',
      'renewal in 30 days. customer unhappy with how the last claim was handled, thinking of switching insurer.'])
    WHEN 'COVERAGE_CHANGE' THEN util_pick(ARRAY[
      'wants to add theft coverage and glass, asked how much more per month.',
      'customer asks to raise the deductible to lower the premium. send new quote by email.'])
    WHEN 'BILLING_ISSUE' THEN util_pick(ARRAY[
      'auto debit failed twice, card expired. customer will pay by transfer this week.',
      'says he already paid installment 3 but the system shows overdue. sent proof of payment to billing.'])
    WHEN 'COMPLAINT' THEN util_pick(ARRAY[
      'customer angry, adjuster never called back after the accident. wants a manager to call him today.',
      'complains the workshop took 3 weeks and returned the car dirty. wants compensation.'])
    WHEN 'FRAUD_SUSPICION' THEN util_pick(ARRAY[
      'contact phone is the same as other policyholders, also insisted on a cash refund. flagging for SIU.',
      'asked twice to add theft coverage right after buying the policy, vague about where he parks. unusual.'])
    WHEN 'CROSS_SELL' THEN util_pick(ARRAY[
      'good customer, no claims in 5 yrs, interested in life insurance and home policy.',
      'has 2 more cars in the family, ask about multi-vehicle discount.'])
    WHEN 'VEHICLE_OR_DRIVER_CHANGE' THEN util_pick(ARRAY[
      'changed plate after replacing the vehicle, please update the vehicle record.',
      'son just got his license, wants to add him as secondary driver.'])
    ELSE util_pick(ARRAY[
      'sent policy documents by email as requested.',
      'customer prefers WhatsApp contact after 6pm.'])
  END
ELSE
  CASE cat
    WHEN 'RENEWAL_RISK' THEN 'cliente tiene cotización de la competencia como 20% más barata, dice que no renueva si no igualamos. ¿hay descuento?'
    WHEN 'COVERAGE_CHANGE' THEN 'quiere agregar hurto y vidrios, preguntó cuánto sube la cuota mensual.'
    WHEN 'BILLING_ISSUE' THEN 'el débito automático falló dos veces, tarjeta vencida. paga por transferencia esta semana.'
    WHEN 'COMPLAINT' THEN 'cliente molesto, el ajustador nunca le devolvió la llamada después del choque. quiere que lo llame un gerente hoy.'
    WHEN 'FRAUD_SUSPICION' THEN 'el celular de contacto es el mismo de otros asegurados y pidió la devolución en efectivo. se marca para SIU.'
    WHEN 'CROSS_SELL' THEN 'buen cliente, sin siniestros hace 5 años, le interesa seguro de vida y de hogar.'
    WHEN 'VEHICLE_OR_DRIVER_CHANGE' THEN 'cambió de placa por cambio de vehículo, actualizar el registro.'
    ELSE 'se enviaron los documentos de la póliza por correo como pidió.'
  END
END
$$;

-- PQRS = Peticion, Queja, Reclamo, Sugerencia
CREATE FUNCTION ai_pqrs_text(topic text, sev text, lang text, claim text) RETURNS text
LANGUAGE sql VOLATILE AS $$
SELECT replace(
  CASE WHEN lang = 'EN' THEN
    CASE topic
      WHEN 'DENIED_CLAIM'  THEN 'I am writing to dispute the rejection of my claim {claim}. I paid my premium on time and the loss falls under my coverage. The rejection letter did not explain which exclusion applies. I request a detailed written justification and a new review of my file.'
      WHEN 'DELAY'         THEN 'My claim {claim} has been open for weeks and I have received no clear answer. The adjuster does not return my calls and I have been without my vehicle during this time. I request an immediate update and a committed date for the decision.'
      WHEN 'WRONG_CHARGE'  THEN 'I was charged an amount that does not match my policy for the last installment. I contacted the call center twice and nobody corrected it. I request a refund of the difference and a corrected invoice.'
      WHEN 'POOR_SERVICE'  THEN 'The service I received after my accident was unacceptable. The staff were rude, they gave me contradictory information and I had to repeat my story to four different people.'
      WHEN 'CANCELLATION'  THEN 'I request the cancellation of my policy and a refund of the unused premium. I sold the vehicle last month and I am still being invoiced.'
      ELSE 'I suggest that you let customers upload photos of the damage directly in the app and follow the claim step by step. It would avoid many phone calls and make the process more transparent.'
    END ||
    CASE sev
      WHEN 'MEDIUM'   THEN ' Please treat this request as a priority.'
      WHEN 'HIGH'     THEN ' If this is not solved in the next days I will consult a lawyer and move my insurance to another company.'
      WHEN 'CRITICAL' THEN ' I have already contacted the financial consumer protection authority and I will make this case public on social media if I do not receive a solution within five business days.'
      ELSE ''
    END
  ELSE
    CASE topic
      WHEN 'DENIED_CLAIM'  THEN 'Escribo para controvertir el rechazo de mi siniestro {claim}. Pagué mi prima a tiempo y el evento está dentro de mi cobertura. La carta de rechazo no explica qué exclusión aplica. Solicito una justificación detallada por escrito y una nueva revisión de mi caso.'
      WHEN 'DELAY'         THEN 'Mi siniestro {claim} lleva semanas abierto y no he recibido una respuesta clara. El ajustador no me devuelve las llamadas y he estado sin mi vehículo todo este tiempo. Solicito una actualización inmediata y una fecha concreta para la decisión.'
      WHEN 'WRONG_CHARGE'  THEN 'Me cobraron en la última cuota un valor que no corresponde a mi póliza. Llamé dos veces a la línea de atención y nadie lo corrigió. Solicito la devolución de la diferencia y una factura corregida.'
      WHEN 'POOR_SERVICE'  THEN 'La atención que recibí después de mi accidente fue inaceptable. El personal fue grosero, me dieron información contradictoria y tuve que contar mi caso a cuatro personas distintas.'
      WHEN 'CANCELLATION'  THEN 'Solicito la cancelación de mi póliza y la devolución de la prima no utilizada. Vendí el vehículo el mes pasado y me siguen facturando.'
      ELSE 'Sugiero que permitan a los clientes subir las fotos del daño directamente en la aplicación y seguir el siniestro paso a paso. Evitaría muchas llamadas y haría el proceso más transparente.'
    END ||
    CASE sev
      WHEN 'MEDIUM'   THEN ' Por favor traten esta solicitud como prioritaria.'
      WHEN 'HIGH'     THEN ' Si esto no se resuelve en los próximos días consultaré a un abogado y me llevaré mi seguro a otra compañía.'
      WHEN 'CRITICAL' THEN ' Ya me comuniqué con la autoridad de protección al consumidor financiero y haré público este caso en redes sociales si no recibo una solución en cinco días hábiles.'
      ELSE ''
    END
  END, '{claim}', COALESCE(claim, 'my claim'))
$$;

-- ---------------------------------------------------------------------
-- 16.2 New structured columns (useful for Cortex Analyst and agents)
-- ---------------------------------------------------------------------
ALTER TABLE customer
  ADD COLUMN preferred_language CHAR(2) NOT NULL DEFAULT 'ES' CHECK (preferred_language IN ('ES','EN')),
  ADD COLUMN preferred_contact  VARCHAR(10) CHECK (preferred_contact IN ('WHATSAPP','PHONE','EMAIL','SMS')),
  ADD COLUMN nps_score          SMALLINT CHECK (nps_score BETWEEN 0 AND 10),
  ADD COLUMN nps_surveyed_at    DATE;

UPDATE customer
SET preferred_language = CASE WHEN random() < (SELECT es_share FROM _ai_cfg) THEN 'ES' ELSE 'EN' END,
    preferred_contact  = (ARRAY['WHATSAPP','WHATSAPP','PHONE','EMAIL','SMS'])[1 + floor(random() * 5)::int];

-- NPS survey for ~40% of customers; customers with rejected claims score lower
UPDATE customer c
SET nps_score       = GREATEST(0, LEAST(10, (7 + floor(random() * 4) - 3 * x.rejected)::int)),
    nps_surveyed_at = CURRENT_DATE - floor(random() * 180)::int
FROM (SELECT cu.customer_id, COALESCE(r.rejected, 0) AS rejected
      FROM customer cu
      LEFT JOIN (SELECT p.customer_id, COUNT(*) AS rejected
                 FROM claim cl JOIN policy p ON p.policy_id = cl.policy_id
                 WHERE cl.status_id = 4
                 GROUP BY p.customer_id) r ON r.customer_id = cu.customer_id) x
WHERE x.customer_id = c.customer_id AND random() < 0.40;

ALTER TABLE claim
  ADD COLUMN fnol_channel         VARCHAR(12) CHECK (fnol_channel IN ('APP','CALL_CENTER','AGENT','WHATSAPP','WEB')),
  ADD COLUMN weather_condition    VARCHAR(10) CHECK (weather_condition IN ('CLEAR','RAIN','FOG','HAIL')),
  ADD COLUMN road_type            VARCHAR(12) CHECK (road_type IN ('URBAN','HIGHWAY','RURAL','PARKING_LOT')),
  ADD COLUMN injuries_reported    BOOLEAN,
  ADD COLUMN witness_count        SMALLINT,
  ADD COLUMN photo_count          SMALLINT,
  ADD COLUMN has_dashcam          BOOLEAN,
  ADD COLUMN telematics_speed_kmh SMALLINT;                -- only for some collisions

DROP TABLE IF EXISTS _ai_cx;
CREATE TEMP TABLE _ai_cx AS
SELECT s.claim_id, s.profile, s.claim_type_id,
       random() AS r1, random() AS r2, random() AS r3, random() AS r4,
       random() AS r5, random() AS r6, random() AS r7
FROM _cs s;

UPDATE claim cl
SET fnol_channel = CASE WHEN x.profile IS NOT NULL
                        THEN (ARRAY['CALL_CENTER','CALL_CENTER','AGENT','WHATSAPP','APP'])[1 + floor(x.r1 * 5)::int]
                        ELSE (ARRAY['APP','APP','APP','WHATSAPP','WHATSAPP','CALL_CENTER','CALL_CENTER','AGENT','WEB'])[1 + floor(x.r1 * 9)::int] END,
    weather_condition = CASE WHEN x.r2 < 0.70 THEN 'CLEAR' WHEN x.r2 < 0.92 THEN 'RAIN' WHEN x.r2 < 0.97 THEN 'FOG' ELSE 'HAIL' END,
    road_type = CASE WHEN x.claim_type_id IN (2,6)
                     THEN CASE WHEN x.r3 < 0.6 THEN 'URBAN' ELSE 'PARKING_LOT' END
                     ELSE CASE WHEN x.r3 < 0.55 THEN 'URBAN' WHEN x.r3 < 0.80 THEN 'HIGHWAY' WHEN x.r3 < 0.92 THEN 'RURAL' ELSE 'PARKING_LOT' END END,
    injuries_reported = (x.claim_type_id = 8) OR (x.claim_type_id IN (1,5) AND x.r4 < 0.10),
    witness_count = CASE WHEN x.profile IN ('EARLY_THEFT','INFLATED','LAPSE') THEN 0
                         WHEN x.claim_type_id IN (1,5) THEN floor(x.r5 * 4)::int
                         ELSE floor(x.r5 * 2)::int END,
    photo_count = CASE WHEN x.profile = 'EARLY_THEFT' THEN 0
                       WHEN x.profile = 'INFLATED' THEN floor(x.r6 * 2)::int
                       ELSE 2 + floor(x.r6 * 9)::int END,
    has_dashcam = (x.r7 < 0.06),
    telematics_speed_kmh = CASE WHEN x.claim_type_id IN (1,5,8) AND x.r7 < 0.30 THEN (20 + floor(x.r1 * 90))::int END
FROM _ai_cx x
WHERE x.claim_id = cl.claim_id;

-- ---------------------------------------------------------------------
-- 16.3 New tables
-- ---------------------------------------------------------------------
CREATE TABLE claim_narrative (
    narrative_id    INT PRIMARY KEY,
    claim_id        INT NOT NULL REFERENCES claim(claim_id),
    language        CHAR(2) NOT NULL,
    source_channel  VARCHAR(12),
    narrative_text  TEXT NOT NULL,                         -- first notice of loss, written by the customer
    created_at      TIMESTAMP NOT NULL
);

CREATE TABLE adjuster_note (
    note_id      INT PRIMARY KEY,
    claim_id     INT NOT NULL REFERENCES claim(claim_id),
    adjuster_id  INT NOT NULL REFERENCES adjuster(adjuster_id),
    note_type    VARCHAR(20) NOT NULL
                 CHECK (note_type IN ('INSPECTION','PHONE_FOLLOWUP','SIU_OBSERVATION','SETTLEMENT','DENIAL_RATIONALE')),
    note_text    TEXT NOT NULL,                            -- may contain customer phone / document (PII on purpose)
    created_at   TIMESTAMP NOT NULL
);

CREATE TABLE customer_feedback (
    feedback_id   INT PRIMARY KEY,
    claim_id      INT NOT NULL REFERENCES claim(claim_id),
    customer_id   INT NOT NULL REFERENCES customer(customer_id),
    channel       VARCHAR(12) NOT NULL,
    language      CHAR(2) NOT NULL,
    rating        SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),   -- sometimes contradicts the text on purpose
    feedback_text TEXT NOT NULL,
    submitted_at  TIMESTAMP NOT NULL
);

CREATE TABLE call_transcript (
    call_id          INT PRIMARY KEY,
    customer_id      INT NOT NULL REFERENCES customer(customer_id),
    policy_id        INT NOT NULL REFERENCES policy(policy_id),
    claim_id         INT REFERENCES claim(claim_id),
    call_started_at  TIMESTAMP NOT NULL,
    duration_sec     INT NOT NULL,
    queue            VARCHAR(20) NOT NULL,
    transcript_text  TEXT NOT NULL                         -- AGENT / CUSTOMER turns, includes PII on purpose
);

CREATE TABLE policy_annotation (
    annotation_id    INT PRIMARY KEY,
    policy_id        INT NOT NULL REFERENCES policy(policy_id),
    agent_id         INT NOT NULL REFERENCES agent(agent_id),
    annotation_date  DATE NOT NULL,
    annotation_text  TEXT NOT NULL                         -- short, informal notes; the category is NOT stored
);

CREATE TABLE complaint_pqrs (
    pqrs_id         INT PRIMARY KEY,
    customer_id     INT NOT NULL REFERENCES customer(customer_id),
    policy_id       INT NOT NULL REFERENCES policy(policy_id),
    claim_id        INT REFERENCES claim(claim_id),
    pqrs_type       VARCHAR(12) NOT NULL CHECK (pqrs_type IN ('PETICION','QUEJA','RECLAMO','SUGERENCIA')),
    channel         VARCHAR(20) NOT NULL,
    received_at     TIMESTAMP NOT NULL,
    status          VARCHAR(10) NOT NULL CHECK (status IN ('OPEN','RESOLVED','ESCALATED')),
    complaint_text  TEXT NOT NULL
);

CREATE TABLE knowledge_document (
    document_id     SERIAL PRIMARY KEY,
    doc_type        VARCHAR(20) NOT NULL
                    CHECK (doc_type IN ('POLICY_WORDING','CLAIMS_PLAYBOOK','SIU_PROCEDURE','FAQ','REGULATION_SUMMARY')),
    title           VARCHAR(120) NOT NULL,
    coverage_id     INT REFERENCES coverage(coverage_id),
    language        CHAR(2) NOT NULL DEFAULT 'EN',
    version         VARCHAR(10) NOT NULL,
    effective_date  DATE NOT NULL,
    body            TEXT NOT NULL
);

CREATE TABLE ai_eval_label (                               -- ANSWER KEY: do not expose to the model or the agent
    label_id      SERIAL PRIMARY KEY,
    source_table  VARCHAR(30) NOT NULL,
    source_id     INT NOT NULL,
    label_name    VARCHAR(30) NOT NULL,
    label_value   VARCHAR(40) NOT NULL,
    UNIQUE (source_table, source_id, label_name)
);

COMMENT ON TABLE claim_narrative    IS 'Free text: customer first notice of loss (EN/ES). Some narratives contain subtle fraud red flags.';
COMMENT ON TABLE adjuster_note      IS 'Free text: adjuster and SIU notes. Some contain customer phone and document (PII).';
COMMENT ON TABLE customer_feedback  IS 'Free text: post-claim feedback with rating. Includes mixed sentiment, sarcasm and rating/text mismatches.';
COMMENT ON TABLE call_transcript    IS 'Free text: call center transcripts (EN/ES) with PII in the identity check.';
COMMENT ON TABLE policy_annotation  IS 'Free text: short informal agent notes on policies (classification practice).';
COMMENT ON TABLE complaint_pqrs     IS 'Free text: petitions, complaints, claims and suggestions with different severity.';
COMMENT ON TABLE knowledge_document IS 'Knowledge base: policy wording, claims playbooks, SIU procedures, FAQ (for Cortex Search / agent).';
COMMENT ON TABLE ai_eval_label      IS 'Answer key to measure accuracy of AI functions. Keep out of Bronze or load into a separate eval schema.';

-- ---------------------------------------------------------------------
-- 16.4 Knowledge base (static documents)
-- ---------------------------------------------------------------------
INSERT INTO knowledge_document(doc_type, title, coverage_id, language, version, effective_date, body) VALUES
('POLICY_WORDING','Third-party liability - coverage terms',1,'EN','v3','2024-01-01',
 'This coverage pays for bodily injury and property damage caused by the insured vehicle to third parties, up to the insured amount shown in the policy schedule. The insurer manages the defense and the settlement with the third party. The insured must not admit liability or agree to any payment without written authorization from the claims department. Damage to the insured vehicle, to the driver, or to property owned by the insured is not covered under this section.'),
('POLICY_WORDING','Total loss - collision and fire - coverage terms',2,'EN','v3','2024-01-01',
 'A vehicle is declared a total loss when the estimated repair cost exceeds 75 percent of the agreed value shown in the policy. In that case the insurer pays the agreed value minus the deductible, and the salvage becomes the property of the insurer. Total loss also applies when a fire leaves the vehicle unrepairable. The insured must deliver the keys, the registration and the transfer documents before payment.'),
('POLICY_WORDING','Total loss - theft - coverage terms',3,'EN','v3','2024-01-01',
 'This coverage pays the agreed value minus the deductible when the vehicle is stolen and not recovered within 30 days, or when it is recovered with damage above the total loss threshold. A police report must be filed within 48 hours of the discovery of the theft. Claims for theft filed within 30 days of the policy start date, or within 30 days of the date the coverage was added, require enhanced review by the special investigations unit. Losses caused by keys left inside the vehicle are excluded.'),
('POLICY_WORDING','Partial damage - coverage terms',4,'EN','v3','2024-01-01',
 'This coverage pays the cost of repairing the insured vehicle after an accident, minus the deductible. Repairs are carried out at partner workshops unless the insured requests a workshop of their choice and accepts the labor rates approved by the insurer. Estimates above 20 million COP require a second quotation. Pre-existing damage and normal wear are not covered.'),
('POLICY_WORDING','Glass - coverage terms',5,'EN','v2','2023-06-01',
 'Windshield, rear and side windows are covered with no deductible for the first event in each policy year. Repair of chips is preferred over replacement when technically possible. Damage to mirrors, lights and sunroofs is not part of this coverage unless the policy schedule says otherwise.'),
('POLICY_WORDING','Roadside assistance - coverage terms',6,'EN','v2','2023-06-01',
 'Roadside assistance includes towing up to 50 kilometers, battery jump start, tire change, fuel delivery and locksmith service. Each service is limited to four events per policy year. Assistance after an accident is available 24 hours a day through the call center line or the mobile app.'),
('POLICY_WORDING','Personal accident - coverage terms',7,'EN','v2','2023-06-01',
 'Pays medical expenses, disability and death benefits to the driver and the passengers of the insured vehicle after an accident. Benefits are paid up to the insured amount per person. Injuries suffered while the driver was under the influence of alcohol or drugs are excluded. Medical invoices and the clinical history must be provided to the claims department.'),
('POLICY_WORDING','Replacement vehicle - coverage terms',8,'EN','v2','2023-06-01',
 'While the insured vehicle is in the workshop after a covered loss, the insurer provides a rental car for up to 15 days per claim. It applies to partial damage, total loss and theft claims. The category of the rental car depends on the plan. The insured pays the rental deposit with a credit card.'),
('POLICY_WORDING','Legal assistance - coverage terms',9,'EN','v2','2023-06-01',
 'Covers a lawyer for the insured driver after an accident involving injuries or an administrative traffic procedure, including bail costs up to the limit in the schedule. The insurer assigns the lawyer. Fines, penalties and criminal sanctions imposed on the insured are not paid by the insurer.'),
('POLICY_WORDING','General exclusions',NULL,'EN','v4','2024-01-01',
 'The policy does not cover losses caused by driving under the influence of alcohol or drugs, driving without a valid license for the vehicle category, participation in races or speed tests, use of the vehicle for commercial purposes not declared in the policy, intentional acts of the insured, war, terrorism and nuclear risks. The policy also excludes losses that occur while the premium is in arrears beyond the grace period of 30 days.'),
('CLAIMS_PLAYBOOK','First notice of loss - triage and service levels',NULL,'EN','v5','2025-02-01',
 'Every claim must be contacted within 24 hours of the report. Classify severity at intake: level 1 for glass and minor damage, level 2 for collisions without injuries, level 3 for injuries, theft with violence and fires. Level 3 claims are assigned to a senior adjuster the same day. Request the police report, photos, the driver license and the repair estimate. Record the first contact in the claim notes.'),
('CLAIMS_PLAYBOOK','Settlement authority limits',NULL,'EN','v3','2025-02-01',
 'Field adjusters may approve settlements up to 15 million COP. Supervisors may approve up to 60 million COP. Any settlement above 60 million COP, any total loss and any claim under investigation by the special investigations unit requires approval from the claims manager. Splitting payments to avoid authority limits is prohibited and must be reported.'),
('CLAIMS_PLAYBOOK','Repair or total loss decision guide',NULL,'EN','v2','2025-02-01',
 'Compare the approved repair estimate with the agreed value. Between 50 and 75 percent, request a second estimate and a structural inspection. Above 75 percent, declare total loss. For motorcycles the threshold is 65 percent. Document the decision in the claim notes and inform the customer in writing within three business days.'),
('SIU_PROCEDURE','Fraud red flags checklist',NULL,'EN','v6','2025-03-01',
 'Refer a claim to the special investigations unit when two or more indicators are present: loss within 30 days of the policy start or of a coverage increase; no police report for a theft or for a collision with a third party; reporting delay longer than three days without a reasonable explanation; claimed amount close to the insured value; the customer or the third party shares a phone number, address or plate with other policyholders; recurring third parties across unrelated claims; several small claims within the same policy year; repair estimates above the market reference from the same workshop; a claim filed shortly before cancellation for non-payment.'),
('SIU_PROCEDURE','Case opening and escalation',NULL,'EN','v4','2025-03-01',
 'Open the case in the investigation system within two business days of the referral. Preserve all evidence, including call recordings and messages. Interview the insured with a second staff member present. Do not accuse the customer; ask neutral open questions. Close the case with one of four outcomes: confirmed fraud, not fraud, inconclusive or open. Confirmed fraud is communicated to legal and to the claims manager within five business days.'),
('SIU_PROCEDURE','Workshop audit procedure',NULL,'EN','v2','2025-03-01',
 'A workshop is placed on the watchlist when its parts invoices exceed the market reference by more than 40 percent in three or more claims within a quarter, or when labor hours do not match the damage. Audit visits are unannounced. Compare invoiced parts with photos of the replaced parts. Partner status is suspended during the audit.'),
('FAQ','How do I report a claim?',NULL,'EN','v3','2025-01-01',
 'You can report a claim in the mobile app, by WhatsApp, on the website or by calling the claims line 24 hours a day. Have the policy number, the plate, the date and place of the accident and the police report number ready. For a theft, file the police report first. An adjuster will contact you within 24 hours.'),
('FAQ','¿Cómo reporto un siniestro?',NULL,'ES','v3','2025-01-01',
 'Puede reportar el siniestro desde la aplicación, por WhatsApp, en la página web o llamando a la línea de siniestros las 24 horas. Tenga a la mano el número de póliza, la placa, la fecha y el lugar del accidente y el número del denuncio. En caso de hurto, primero debe poner el denuncio. Un ajustador lo contactará dentro de las siguientes 24 horas.'),
('FAQ','What happens if I miss a premium payment?',NULL,'EN','v2','2025-01-01',
 'You have a grace period of 30 days after the due date. During the grace period the policy stays active, but claims may be reviewed more closely. After 30 days without payment the policy is cancelled for non-payment and any loss after that date is not covered. You can pay by card, transfer, PSE or auto debit. Contact the call center if you need a payment agreement.'),
('FAQ','Can I add a driver or change the vehicle?',NULL,'EN','v2','2025-01-01',
 'Yes. Request an endorsement through your agent or the app. Adding a young or inexperienced driver can increase the premium. Changing the vehicle or the plate requires the new registration document and an inspection when the vehicle value is above 80 million COP. The endorsement starts the day after it is approved.'),
('REGULATION_SUMMARY','Complaint handling service standard (PQRS)',NULL,'EN','v2','2025-04-01',
 'Every petition, complaint, claim or suggestion must be registered the same day and acknowledged within three business days. A final answer must be sent within 15 business days. Complaints that mention a regulator, a lawyer or the media are classified as critical and reviewed by the customer care manager within 24 hours. This is the internal service standard of the insurer.'),
('REGULATION_SUMMARY','Data protection and use of AI on customer data',NULL,'EN','v1','2025-06-01',
 'Personal data such as document numbers, phone numbers and emails must be masked before text is shared outside the secure analytics environment. AI models may summarize and classify claim text but must not make final claim decisions. Every automated recommendation that affects a customer must be reviewable by a human and logged with the model name and version.');

-- ---------------------------------------------------------------------
-- 16.5 Claim narratives and adjuster notes (same sample of claims)
--      Stratified: ~65% normal claims + ~7% of each hidden fraud profile
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS _ai_claims;
CREATE TEMP TABLE _ai_claims AS
SELECT row_number() OVER (ORDER BY q.claim_id)::int AS seq, q.*
FROM (
  SELECT cl.claim_id, cl.claim_number, cl.claim_type_id, cl.status_id, cl.occurred_at, cl.reported_at,
         cl.adjuster_id, cl.total_claimed, cl.policy_id, p.customer_id,
         (cl.police_report_number IS NOT NULL) AS has_police,
         s.profile,
         ci.name AS city,
         b.name || ' ' || vm.name AS car,
         w.name AS workshop,
         COALESCE(w.workshop_id <= 4, FALSE) AS susp_workshop,
         (cl.occurred_at::date - p.start_date) AS days_since_start,
         cu.first_name || ' ' || cu.last_name AS cust_name,
         cu.document_number AS cust_doc,
         cu.phone AS cust_phone,
         cu.preferred_language AS lang,
         fi.trigger_reason, fi.outcome, fi.investigator_id,
         (random() < 0.10) AS noisy,
         row_number() OVER (PARTITION BY COALESCE(s.profile, 'NONE') ORDER BY random()) AS rn
  FROM claim cl
  JOIN _cs s            ON s.claim_id = cl.claim_id
  JOIN policy p         ON p.policy_id = cl.policy_id
  JOIN customer cu      ON cu.customer_id = p.customer_id
  JOIN vehicle v        ON v.vehicle_id = p.vehicle_id
  JOIN vehicle_model vm ON vm.model_id = v.model_id
  JOIN vehicle_brand b  ON b.brand_id = vm.brand_id
  JOIN city ci          ON ci.city_id = cl.city_id
  LEFT JOIN repair_order ro        ON ro.claim_id = cl.claim_id
  LEFT JOIN workshop w             ON w.workshop_id = ro.workshop_id
  LEFT JOIN fraud_investigation fi ON fi.claim_id = cl.claim_id
) q
CROSS JOIN _ai_cfg c
WHERE (q.profile IS NULL     AND q.rn <= (c.n_claim_texts * 0.65)::int)
   OR (q.profile IS NOT NULL AND q.rn <= (c.n_claim_texts * 0.07)::int);

INSERT INTO claim_narrative(narrative_id, claim_id, language, source_channel, narrative_text, created_at)
SELECT a.seq, a.claim_id, a.lang, cl.fnol_channel,
       ai_fill(ai_claim_opener(a.claim_type_id, a.lang, a.profile) || ' ' ||
               ai_claim_closer(a.claim_type_id, a.lang, a.profile, a.has_police, a.noisy),
               a.car, a.city, a.occurred_at, a.workshop),
       a.reported_at
FROM _ai_claims a
JOIN claim cl ON cl.claim_id = a.claim_id
ORDER BY a.seq;

DROP TABLE IF EXISTS _ai_notes;
CREATE TEMP TABLE _ai_notes AS
SELECT a.*,
       CASE WHEN a.trigger_reason IS NOT NULL THEN 'SIU_OBSERVATION'
            WHEN a.status_id = 5 THEN 'SETTLEMENT'
            WHEN a.status_id = 4 THEN 'DENIAL_RATIONALE'
            WHEN a.r1 < 0.5 THEN 'INSPECTION'
            ELSE 'PHONE_FOLLOWUP' END AS note_type,
       (ARRAY['COVERAGE_NOT_CONTRACTED','POLICY_LAPSED','EXCLUSION_APPLIES','LATE_REPORTING','INSUFFICIENT_DOCUMENTATION'])[1 + floor(a.r2 * 5)::int] AS denial_reason
FROM (SELECT x.*, random() AS r1, random() AS r2, random() AS r3 FROM _ai_claims x) a;

INSERT INTO adjuster_note(note_id, claim_id, adjuster_id, note_type, note_text, created_at)
SELECT n.seq, n.claim_id,
       CASE WHEN n.note_type = 'SIU_OBSERVATION' THEN n.investigator_id ELSE n.adjuster_id END,
       n.note_type,
       ai_fill(ai_note_text(n.note_type, n.trigger_reason, n.outcome, n.denial_reason, n.susp_workshop),
               n.car, n.city, n.occurred_at, n.workshop, n.days_since_start, n.total_claimed)
       || CASE WHEN n.r3 < 0.25 THEN ' Customer reachable at ' || n.cust_phone || ' (document ' || n.cust_doc || ').' ELSE '' END,
       LEAST(n.reported_at + (2 + floor(n.r2 * 8)::int) * interval '1 day', now()::timestamp)
FROM _ai_notes n
ORDER BY n.seq;

-- ---------------------------------------------------------------------
-- 16.6 Customer feedback (sentiment, topic, sarcasm, rating mismatches)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS _ai_fb;
CREATE TEMP TABLE _ai_fb AS
SELECT row_number() OVER (ORDER BY y.claim_id)::int AS fb_id,
       y.claim_id, y.customer_id, y.lang, y.reported_at, y.r6, y.r7,
       CASE WHEN y.status_id = 5 THEN CASE WHEN y.r1 < 0.55 THEN 'POSITIVE' WHEN y.r1 < 0.75 THEN 'NEUTRAL'
                                           WHEN y.r1 < 0.90 THEN 'MIXED' ELSE 'NEGATIVE' END
            WHEN y.status_id = 4 THEN CASE WHEN y.r1 < 0.75 THEN 'NEGATIVE' WHEN y.r1 < 0.85 THEN 'MIXED' ELSE 'NEUTRAL' END
            ELSE CASE WHEN y.r1 < 0.20 THEN 'POSITIVE' WHEN y.r1 < 0.60 THEN 'NEUTRAL'
                      WHEN y.r1 < 0.90 THEN 'NEGATIVE' ELSE 'MIXED' END
       END AS sentiment,
       (ARRAY['CLAIM_SPEED','COMMUNICATION','WORKSHOP','SETTLEMENT_AMOUNT','PRICE','AGENT'])[1 + floor(y.r2 * 6)::int] AS topic,
       (ARRAY['CLAIM_SPEED','COMMUNICATION','WORKSHOP','SETTLEMENT_AMOUNT','PRICE','AGENT'])[1 + ((floor(y.r2 * 6)::int + 1 + floor(y.r3 * 5)::int) % 6)] AS topic2,
       (y.r4 < 0.35) AS sarcastic,
       (y.r5 < 0.08) AS rating_flipped
FROM (SELECT a.claim_id, a.customer_id, a.lang, a.reported_at, a.status_id,
             random() AS r1, random() AS r2, random() AS r3, random() AS r4,
             random() AS r5, random() AS r6, random() AS r7,
             row_number() OVER (ORDER BY random()) AS rn
      FROM _ai_claims a
      WHERE a.status_id IN (3,4,5)) y
CROSS JOIN _ai_cfg c
WHERE y.rn <= c.n_feedback;

INSERT INTO customer_feedback(feedback_id, claim_id, customer_id, channel, language, rating, feedback_text, submitted_at)
SELECT g.fb_id, g.claim_id, g.customer_id,
       (ARRAY['SURVEY_SMS','SURVEY_SMS','APP_REVIEW','EMAIL','WHATSAPP'])[1 + floor(g.r6 * 5)::int],
       g.lang,
       CASE WHEN g.rating_flipped THEN 6 - g.rb ELSE g.rb END,
       ai_feedback_text(g.sentiment, g.topic, g.topic2, g.lang, g.sarcastic),
       LEAST(g.reported_at + (10 + floor(g.r7 * 40)::int) * interval '1 day', now()::timestamp)
FROM (SELECT f.*,
             CASE f.sentiment
               WHEN 'POSITIVE' THEN CASE WHEN f.r6 < 0.6 THEN 5 ELSE 4 END
               WHEN 'NEGATIVE' THEN CASE WHEN f.r6 < 0.6 THEN 1 ELSE 2 END
               WHEN 'MIXED'    THEN 2 + floor(f.r6 * 3)::int
               ELSE 3 END AS rb
      FROM _ai_fb f) g
ORDER BY g.fb_id;

-- ---------------------------------------------------------------------
-- 16.7 Call transcripts
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS _ai_calls0;
CREATE TEMP TABLE _ai_calls0 AS
SELECT z.customer_id, z.policy_id, z.claim_id, z.claim_number, z.cust_name, z.cust_doc, z.cust_phone, z.lang,
       z.call_date, z.intent, z.r1, z.r2
FROM (
  SELECT y.customer_id, y.policy_id, y.claim_id, y.claim_number, y.cust_name, y.cust_doc, y.cust_phone, y.lang,
         CASE WHEN y.r1 >= 0.45 AND y.r1 < 0.75 THEN y.reported_at
              ELSE LEAST(y.reported_at + (1 + floor(y.r3 * 20)::int) * interval '1 day', now()::timestamp) END AS call_date,
         CASE WHEN y.r1 < 0.45 THEN 'CLAIM_STATUS' WHEN y.r1 < 0.75 THEN 'REPORT_CLAIM' ELSE 'COMPLAINT' END AS intent,
         y.r1, y.r2
  FROM (SELECT a.customer_id, a.policy_id, a.claim_id, a.claim_number, a.cust_name, a.cust_doc, a.cust_phone,
               a.lang, a.reported_at,
               random() AS r1, random() AS r2, random() AS r3,
               row_number() OVER (ORDER BY random()) AS rn
        FROM _ai_claims a) y
  CROSS JOIN _ai_cfg c
  WHERE y.rn <= (c.n_calls * 0.5)::int
  UNION ALL
  SELECT y.customer_id, y.policy_id, NULL::int, NULL::text, y.cust_name, y.cust_doc, y.cust_phone, y.lang,
         now()::timestamp - (1 + floor(y.r3 * 180)::int) * interval '1 day',
         CASE WHEN y.r1 < 0.40 THEN 'PAYMENT_ISSUE' WHEN y.r1 < 0.60 THEN 'CANCEL_POLICY' ELSE 'COVERAGE_QUESTION' END,
         y.r1, y.r2
  FROM (SELECT p.customer_id, p.policy_id,
               cu.first_name || ' ' || cu.last_name AS cust_name,
               cu.document_number AS cust_doc, cu.phone AS cust_phone, cu.preferred_language AS lang,
               random() AS r1, random() AS r2, random() AS r3,
               row_number() OVER (ORDER BY random()) AS rn
        FROM policy p JOIN customer cu ON cu.customer_id = p.customer_id) y
  CROSS JOIN _ai_cfg c
  WHERE y.rn <= (c.n_calls * 0.5)::int
) z;

DROP TABLE IF EXISTS _ai_calls;
CREATE TEMP TABLE _ai_calls AS
SELECT row_number() OVER (ORDER BY c0.call_date, c0.policy_id)::int AS call_id, c0.*,
       CASE WHEN c0.intent = 'COMPLAINT' THEN CASE WHEN c0.r2 < 0.5 THEN 'FRUSTRATED' ELSE 'ANGRY' END
            WHEN c0.r2 < 0.65 THEN 'CALM'
            WHEN c0.r2 < 0.90 THEN 'FRUSTRATED'
            ELSE 'ANGRY' END AS mood
FROM _ai_calls0 c0;

INSERT INTO call_transcript(call_id, customer_id, policy_id, claim_id, call_started_at, duration_sec, queue, transcript_text)
SELECT k.call_id, k.customer_id, k.policy_id, k.claim_id, k.call_date,
       90 + floor(k.r1 * 600)::int,
       CASE k.intent WHEN 'CLAIM_STATUS' THEN 'CLAIMS' WHEN 'REPORT_CLAIM' THEN 'CLAIMS'
                     WHEN 'COMPLAINT' THEN 'CUSTOMER_CARE' WHEN 'PAYMENT_ISSUE' THEN 'BILLING'
                     WHEN 'CANCEL_POLICY' THEN 'RETENTION' ELSE 'SALES_SUPPORT' END,
       ai_call_text(k.intent, k.lang, k.mood, k.cust_name, k.cust_doc, k.cust_phone, k.claim_number)
FROM _ai_calls k
ORDER BY k.call_id;

-- ---------------------------------------------------------------------
-- 16.8 Policy annotations (ring customers are over-sampled on purpose)
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS _ai_ann0;
CREATE TEMP TABLE _ai_ann0 AS
SELECT row_number() OVER (ORDER BY y.policy_id)::int AS annotation_id,
       y.policy_id, y.agent_id, y.lang, y.start_date, y.end_date, y.is_ring, y.status_id,
       y.cancellation_reason, y.r1, y.r2, y.r3
FROM (SELECT p.policy_id, p.agent_id, p.start_date, p.end_date, p.status_id, p.cancellation_reason,
             cu.preferred_language AS lang,
             (p.customer_id % 30 = 7) AS is_ring,
             random() AS r1, random() AS r2, random() AS r3,
             row_number() OVER (PARTITION BY (p.customer_id % 30 = 7) ORDER BY random()) AS rn
      FROM policy p JOIN customer cu ON cu.customer_id = p.customer_id) y
CROSS JOIN _ai_cfg c
WHERE (y.is_ring     AND y.rn <= (c.n_annotations * 0.2)::int)
   OR (NOT y.is_ring AND y.rn <= (c.n_annotations * 0.8)::int);

DROP TABLE IF EXISTS _ai_ann;
CREATE TEMP TABLE _ai_ann AS
SELECT a.*,
       CASE WHEN a.is_ring AND a.r1 < 0.45 THEN 'FRAUD_SUSPICION'
            WHEN a.status_id = 3 AND a.cancellation_reason = 'NON_PAYMENT' AND a.r1 < 0.70 THEN 'BILLING_ISSUE'
            WHEN a.r1 < 0.02 THEN 'FRAUD_SUSPICION'
            WHEN a.r2 < 0.22 THEN 'RENEWAL_RISK'
            WHEN a.r2 < 0.40 THEN 'COVERAGE_CHANGE'
            WHEN a.r2 < 0.55 THEN 'BILLING_ISSUE'
            WHEN a.r2 < 0.65 THEN 'COMPLAINT'
            WHEN a.r2 < 0.75 THEN 'CROSS_SELL'
            WHEN a.r2 < 0.85 THEN 'VEHICLE_OR_DRIVER_CHANGE'
            ELSE 'GENERAL_NOTE' END AS category
FROM _ai_ann0 a;

INSERT INTO policy_annotation(annotation_id, policy_id, agent_id, annotation_date, annotation_text)
SELECT a.annotation_id, a.policy_id, a.agent_id,
       a.start_date + floor(a.r3 * GREATEST(0, LEAST(a.end_date, CURRENT_DATE) - a.start_date + 1))::int,
       ai_annotation_text(a.category, a.lang)
FROM _ai_ann a
ORDER BY a.annotation_id;

-- ---------------------------------------------------------------------
-- 16.9 Complaints (PQRS): half from rejected claims, half from the rest
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS _ai_pq0;
CREATE TEMP TABLE _ai_pq0 AS
SELECT row_number() OVER (ORDER BY y.claim_id)::int AS pqrs_id,
       y.claim_id, y.claim_number, y.status_id, y.reported_at, y.policy_id, y.customer_id, y.lang,
       y.r1, y.r2, y.r3, y.r4, y.r5,
       CASE WHEN y.status_id = 4
            THEN CASE WHEN y.r1 < 0.70 THEN 'DENIED_CLAIM' WHEN y.r1 < 0.85 THEN 'DELAY' ELSE 'POOR_SERVICE' END
            ELSE CASE WHEN y.r1 < 0.40 THEN 'DELAY' WHEN y.r1 < 0.65 THEN 'WRONG_CHARGE' WHEN y.r1 < 0.85 THEN 'POOR_SERVICE'
                      WHEN y.r1 < 0.90 THEN 'CANCELLATION' ELSE 'SUGGESTION' END
       END AS topic
FROM (SELECT cl.claim_id, cl.claim_number, cl.status_id, cl.reported_at, p.policy_id, p.customer_id,
             cu.preferred_language AS lang,
             random() AS r1, random() AS r2, random() AS r3, random() AS r4, random() AS r5,
             row_number() OVER (PARTITION BY (cl.status_id = 4) ORDER BY random()) AS rn
      FROM claim cl
      JOIN policy p    ON p.policy_id = cl.policy_id
      JOIN customer cu ON cu.customer_id = p.customer_id) y
CROSS JOIN _ai_cfg c
WHERE y.rn <= (c.n_pqrs * 0.5)::int;

DROP TABLE IF EXISTS _ai_pq;
CREATE TEMP TABLE _ai_pq AS
SELECT t.*,
       CASE WHEN t.topic = 'SUGGESTION' THEN 'LOW'
            WHEN t.r2 < 0.30 THEN 'LOW'
            WHEN t.r2 < 0.70 THEN 'MEDIUM'
            WHEN t.r2 < 0.95 THEN 'HIGH'
            ELSE 'CRITICAL' END AS severity,
       CASE t.topic WHEN 'DENIED_CLAIM' THEN 'RECLAMO' WHEN 'WRONG_CHARGE' THEN 'RECLAMO'
                    WHEN 'CANCELLATION' THEN 'PETICION' WHEN 'SUGGESTION' THEN 'SUGERENCIA'
                    ELSE 'QUEJA' END AS pqrs_type
FROM _ai_pq0 t;

INSERT INTO complaint_pqrs(pqrs_id, customer_id, policy_id, claim_id, pqrs_type, channel, received_at, status, complaint_text)
SELECT q.pqrs_id, q.customer_id, q.policy_id,
       CASE WHEN q.topic IN ('DENIED_CLAIM','DELAY','POOR_SERVICE') THEN q.claim_id END,
       q.pqrs_type,
       (ARRAY['EMAIL','WEB_FORM','PHONE','REGULATOR_PORTAL'])[1 + floor(q.r3 * 4)::int],
       LEAST(q.reported_at + (5 + floor(q.r4 * 55)::int) * interval '1 day', now()::timestamp),
       CASE WHEN q.r5 < 0.60 THEN 'RESOLVED' WHEN q.r5 < 0.85 THEN 'OPEN' ELSE 'ESCALATED' END,
       ai_pqrs_text(q.topic, q.severity, q.lang, q.claim_number)
FROM _ai_pq q
ORDER BY q.pqrs_id;

-- ---------------------------------------------------------------------
-- 16.10 Answer key (ai_eval_label): what each text "should" be classified as
--       customer_feedback.main_topic: for MIXED it is the NEGATIVE topic;
--       it is not stored for NEUTRAL or sarcastic texts.
-- ---------------------------------------------------------------------
INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'claim', s.claim_id, 'hidden_fraud_profile', s.profile
FROM _cs s WHERE s.profile IS NOT NULL;

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'claim_narrative', a.seq, 'claim_type', ct.name
FROM _ai_claims a JOIN claim_type ct ON ct.claim_type_id = a.claim_type_id
UNION ALL
SELECT 'claim_narrative', a.seq, 'has_red_flags', CASE WHEN a.profile IS NULL THEN 'FALSE' ELSE 'TRUE' END
FROM _ai_claims a
UNION ALL
SELECT 'claim_narrative', a.seq, 'language', a.lang::text
FROM _ai_claims a;

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'adjuster_note', n.seq, 'note_type', n.note_type FROM _ai_notes n
UNION ALL
SELECT 'adjuster_note', n.seq, 'denial_reason', n.denial_reason FROM _ai_notes n WHERE n.note_type = 'DENIAL_RATIONALE'
UNION ALL
SELECT 'adjuster_note', n.seq, 'siu_outcome', n.outcome FROM _ai_notes n WHERE n.note_type = 'SIU_OBSERVATION';

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'customer_feedback', f.fb_id, 'sentiment', f.sentiment FROM _ai_fb f
UNION ALL
SELECT 'customer_feedback', f.fb_id, 'main_topic', CASE WHEN f.sentiment = 'MIXED' THEN f.topic2 ELSE f.topic END
FROM _ai_fb f
WHERE f.sentiment IN ('POSITIVE','MIXED') OR (f.sentiment = 'NEGATIVE' AND NOT f.sarcastic)
UNION ALL
SELECT 'customer_feedback', f.fb_id, 'is_sarcastic', CASE WHEN f.sentiment = 'NEGATIVE' AND f.sarcastic THEN 'TRUE' ELSE 'FALSE' END
FROM _ai_fb f
UNION ALL
SELECT 'customer_feedback', f.fb_id, 'rating_text_mismatch', CASE WHEN f.rating_flipped THEN 'TRUE' ELSE 'FALSE' END
FROM _ai_fb f;

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'call_transcript', k.call_id, 'intent', k.intent FROM _ai_calls k
UNION ALL
SELECT 'call_transcript', k.call_id, 'customer_emotion', k.mood FROM _ai_calls k;

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'policy_annotation', a.annotation_id, 'category', a.category FROM _ai_ann a;

INSERT INTO ai_eval_label(source_table, source_id, label_name, label_value)
SELECT 'complaint_pqrs', q.pqrs_id, 'pqrs_type', q.pqrs_type FROM _ai_pq q
UNION ALL
SELECT 'complaint_pqrs', q.pqrs_id, 'severity', q.severity FROM _ai_pq q
UNION ALL
SELECT 'complaint_pqrs', q.pqrs_id, 'root_cause', q.topic FROM _ai_pq q;

-- ---------------------------------------------------------------------
-- 16.11 Indexes for the new tables
-- ---------------------------------------------------------------------
CREATE INDEX ix_narrative_claim     ON claim_narrative(claim_id);
CREATE INDEX ix_adjnote_claim       ON adjuster_note(claim_id);
CREATE INDEX ix_feedback_claim      ON customer_feedback(claim_id);
CREATE INDEX ix_feedback_customer   ON customer_feedback(customer_id);
CREATE INDEX ix_call_customer       ON call_transcript(customer_id);
CREATE INDEX ix_call_claim          ON call_transcript(claim_id);
CREATE INDEX ix_annotation_policy   ON policy_annotation(policy_id);
CREATE INDEX ix_pqrs_customer       ON complaint_pqrs(customer_id);
CREATE INDEX ix_evallabel_source    ON ai_eval_label(source_table, source_id);

-- Quick sanity checks (uncomment to run):
-- SELECT label_name, label_value, COUNT(*) FROM ai_eval_label
--  WHERE source_table IN ('customer_feedback','call_transcript','complaint_pqrs') GROUP BY 1,2 ORDER BY 1,3 DESC;
-- SELECT n.narrative_text, l.label_value AS has_red_flags
--   FROM claim_narrative n JOIN ai_eval_label l
--     ON l.source_table = 'claim_narrative' AND l.source_id = n.narrative_id AND l.label_name = 'has_red_flags'
--  ORDER BY random() LIMIT 10;

-- =====================================================================
-- 17. CLEAN UP
-- =====================================================================
-- reset every SERIAL sequence to the real max id
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT c.table_name, c.column_name, pg_get_serial_sequence('insurance_core.' || c.table_name, c.column_name) AS seq
           FROM information_schema.columns c
           WHERE c.table_schema = 'insurance_core' AND c.column_default LIKE 'nextval%'
  LOOP
    EXECUTE format('SELECT setval(%L, COALESCE((SELECT max(%I) FROM insurance_core.%I), 1))',
                   r.seq, r.column_name, r.table_name);
  END LOOP;
END $$;

-- drop the text-generation helpers created in section 16
DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT p.oid::regprocedure AS sig
           FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname = 'insurance_core' AND left(p.proname, 3) = 'ai_'
  LOOP
    EXECUTE 'DROP FUNCTION ' || f.sig;
  END LOOP;
END $$;

DROP FUNCTION util_pick(text[]);
ANALYZE;

-- Row counts
SELECT relname AS table_name, n_live_tup AS approx_rows
FROM pg_stat_user_tables WHERE schemaname = 'insurance_core' ORDER BY relname;
