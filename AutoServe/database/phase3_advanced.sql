-- ============================================================
-- AUTOSERVE PHASE 3 - ADVANCED SQL OBJECTS
-- Run AFTER schema.sql and sample_data.sql. Safe to re-run.
-- In MySQL Workbench: open this file and execute the whole script.
-- ============================================================
USE autoserve_db;

DROP TRIGGER   IF EXISTS trg_booking_validate_status;
DROP TRIGGER   IF EXISTS trg_booking_audit_create;
DROP TRIGGER   IF EXISTS trg_booking_audit_complete;
DROP TRIGGER   IF EXISTS trg_booking_release_slot;
DROP PROCEDURE IF EXISTS sp_book_service;
DROP FUNCTION  IF EXISTS fn_active_bookings;

DELIMITER $$

-- ------------------------------------------------------------
-- FUNCTION: number of active bookings in a slot.
-- Used by: sp_book_service, Browse Slots, Book Service, Reports.
-- ------------------------------------------------------------
CREATE FUNCTION fn_active_bookings(p_slot_id INT)
RETURNS INT
READS SQL DATA
BEGIN
    DECLARE v_count INT DEFAULT 0;
    SELECT COUNT(*) INTO v_count
      FROM ServiceBooking
     WHERE slot_id = p_slot_id
       AND status IN ('PENDING','CONFIRMED','IN_PROGRESS');
    RETURN v_count;
END$$

-- ------------------------------------------------------------
-- PROCEDURE: transaction-safe booking.
-- The slot row is locked (FOR UPDATE) so two owners cannot take
-- the last seat at the same time. Any failure rolls back and the
-- error is returned to the application.
-- Used by: Book Service page (action = book).
-- ------------------------------------------------------------
CREATE PROCEDURE sp_book_service(
    IN  p_owner_id        INT,
    IN  p_vehicle_id      INT,
    IN  p_slot_id         INT,
    IN  p_service_type_id INT,
    IN  p_notes           TEXT,
    OUT p_booking_id      INT
)
BEGIN
    DECLARE v_capacity INT;
    DECLARE v_status   VARCHAR(10);
    DECLARE v_date     DATE;
    DECLARE v_dummy    INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    -- Vehicle must belong to the owner
    SELECT vehicle_id INTO v_dummy
      FROM Vehicle
     WHERE vehicle_id = p_vehicle_id AND owner_id = p_owner_id;
    IF v_dummy IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Choose one of your own vehicles.';
    END IF;

    SET v_dummy = NULL;
    SELECT service_type_id INTO v_dummy
      FROM ServiceType WHERE service_type_id = p_service_type_id;
    IF v_dummy IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Selected service type does not exist.';
    END IF;

    -- Lock the slot row to serialize competing bookings
    SELECT capacity, status, slot_date
      INTO v_capacity, v_status, v_date
      FROM ServiceSlot
     WHERE slot_id = p_slot_id
       FOR UPDATE;

    IF v_status IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This slot does not exist.';
    END IF;
    IF v_status <> 'OPEN' OR v_date < CURDATE() THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This slot is not available.';
    END IF;
    IF fn_active_bookings(p_slot_id) >= v_capacity THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Slot is fully booked.';
    END IF;

    SET v_dummy = NULL;
    SELECT booking_id INTO v_dummy
      FROM ServiceBooking
     WHERE vehicle_id = p_vehicle_id AND slot_id = p_slot_id
       AND status IN ('PENDING','CONFIRMED','IN_PROGRESS')
     LIMIT 1;
    IF v_dummy IS NOT NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'This vehicle already has an active booking in this slot.';
    END IF;

    INSERT INTO ServiceBooking (owner_id, vehicle_id, slot_id, service_type_id, notes)
    VALUES (p_owner_id, p_vehicle_id, p_slot_id, p_service_type_id, p_notes);
    SET p_booking_id = LAST_INSERT_ID();

    -- Mark the slot FULL when the last seat is taken
    IF fn_active_bookings(p_slot_id) >= v_capacity THEN
        UPDATE ServiceSlot SET status = 'FULL' WHERE slot_id = p_slot_id;
    END IF;

    COMMIT;
END$$

-- ------------------------------------------------------------
-- TRIGGER: database-level status workflow rule (BEFORE UPDATE).
-- PENDING -> CONFIRMED | CANCELLED
-- CONFIRMED -> IN_PROGRESS | CANCELLED
-- IN_PROGRESS -> COMPLETED
-- COMPLETED / CANCELLED are final. Also stamps completed_at.
-- ------------------------------------------------------------
CREATE TRIGGER trg_booking_validate_status
BEFORE UPDATE ON ServiceBooking
FOR EACH ROW
BEGIN
    IF NEW.status <> OLD.status THEN
        IF NOT (
               (OLD.status = 'PENDING'     AND NEW.status IN ('CONFIRMED','CANCELLED'))
            OR (OLD.status = 'CONFIRMED'   AND NEW.status IN ('IN_PROGRESS','CANCELLED'))
            OR (OLD.status = 'IN_PROGRESS' AND NEW.status = 'COMPLETED')
        ) THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Invalid booking status change.';
        END IF;
        IF NEW.status = 'COMPLETED' AND NEW.completed_at IS NULL THEN
            SET NEW.completed_at = NOW();
        END IF;
    END IF;
END$$

-- ------------------------------------------------------------
-- TRIGGER: automatic audit row on every status change
-- (including completion). changed_by comes from the session
-- variable @app_user, which the PHP app sets to the user's email.
-- ------------------------------------------------------------
CREATE TRIGGER trg_booking_audit_complete
AFTER UPDATE ON ServiceBooking
FOR EACH ROW
BEGIN
    IF NEW.status <> OLD.status THEN
        INSERT INTO BookingAudit (booking_id, old_status, new_status, changed_by, remarks)
        VALUES (NEW.booking_id, OLD.status, NEW.status,
                COALESCE(@app_user, USER()),
                IF(NEW.status = 'COMPLETED', 'Service completed',
                   CONCAT('Status changed to ', NEW.status)));
    END IF;
END$$

-- Audit row when a booking is first created
CREATE TRIGGER trg_booking_audit_create
AFTER INSERT ON ServiceBooking
FOR EACH ROW
BEGIN
    INSERT INTO BookingAudit (booking_id, old_status, new_status, changed_by, remarks)
    VALUES (NEW.booking_id, NULL, NEW.status, COALESCE(@app_user, USER()), 'Booking created');
END$$

-- Re-open a FULL slot when a booking is cancelled or completed
CREATE TRIGGER trg_booking_release_slot
AFTER UPDATE ON ServiceBooking
FOR EACH ROW
BEGIN
    IF NEW.status <> OLD.status AND NEW.status IN ('CANCELLED','COMPLETED') THEN
        UPDATE ServiceSlot
           SET status = 'OPEN'
         WHERE slot_id = NEW.slot_id
           AND status = 'FULL'
           AND fn_active_bookings(NEW.slot_id) < capacity;
    END IF;
END$$

DELIMITER ;
