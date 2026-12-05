-- +micrate Up
-- SQL in section 'Up' is executed when this migration is applied

-- Indexes matching the sort order of the staff-api bookings list
-- (`GET /api/staff/v1/bookings`), which pages with a cursor on
-- (series flag, COALESCE(created, 0), id). With them a page is read in index
-- order from the cursor and stops after `limit` rows, instead of scanning and
-- sorting every booking of the tenant on each request.
--
-- The series flag expressions must stay identical to the ones in staff-api's
-- `Bookings#index` (`expanded_series`), otherwise these indexes are not used.

-- requests with include_deleted=true
CREATE INDEX CONCURRENTLY IF NOT EXISTS bookings_list_order_idx
  ON bookings (tenant_id, booking_type, (recurrence_type <> 'NONE' AND NOT rejected), COALESCE(created, 0), id);

-- default requests, which exclude deleted bookings
CREATE INDEX CONCURRENTLY IF NOT EXISTS bookings_list_order_active_idx
  ON bookings (tenant_id, booking_type, (recurrence_type <> 'NONE' AND NOT deleted AND NOT rejected), COALESCE(created, 0), id)
  WHERE deleted = FALSE;

-- +micrate Down
-- SQL section 'Down' is executed when this migration is rolled back

DROP INDEX IF EXISTS bookings_list_order_active_idx;
DROP INDEX IF EXISTS bookings_list_order_idx;
