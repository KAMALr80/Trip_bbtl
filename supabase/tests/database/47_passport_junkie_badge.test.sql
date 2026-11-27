-- Founder review: junkie_rank's Passport Junkie badge follows the deck (R-703): 10 stamped
-- countries, read from the same server count as the passport level (passport_progress). It calls
-- trip_private.junkie_rank: the public wrapper is service_role only since the least-privilege pass.
BEGIN;
\ir ../_helpers.psql
SELECT plan(5);

SELECT tests.create_user('nine', 30);
SELECT tests.create_user('ten', 30);
INSERT INTO public.passport_progress (user_id, countries, level, stars)
VALUES (tests.user_id('nine'), 9, 'globetrotter', 0),
       (tests.user_id('ten'), 10, 'passport_junkie', 0);

SELECT tests.authenticate_as(tests.user_id('nine'));
SELECT is((SELECT passport_junkie FROM trip_private.junkie_rank(tests.user_id('nine'))), false,
          '9 countries is not a Passport Junkie yet');
SELECT tests.clear_authentication();

SELECT tests.authenticate_as(tests.user_id('ten'));
SELECT is((SELECT passport_junkie FROM trip_private.junkie_rank(tests.user_id('ten'))), true,
          '10 countries makes a Passport Junkie (R-703)');
SELECT tests.clear_authentication();

-- Someone with no passport yet.
SELECT tests.create_user('new', 30);
SELECT tests.authenticate_as(tests.user_id('new'));
SELECT is((SELECT passport_junkie FROM trip_private.junkie_rank(tests.user_id('new'))), false,
          'no stamps, no badge');
SELECT tests.clear_authentication();

-- Through real stamps (refresh_passport, as stamp_trip calls it). Window Seat trips give passport
-- stamps, so they count toward the 10 countries like any trip (R-355, R-703). At-home culture
-- rooms give postcards, which aren't countries (R-366), so they never make a Passport Junkie.
SELECT tests.create_user('window', 30);
SELECT tests.create_user('athome', 30);
CREATE TEMP TABLE places (n int, country text);
INSERT INTO places VALUES (1,'Portugal'),(2,'Japan'),(3,'Peru'),(4,'Kenya'),(5,'Norway'),
                          (6,'Chile'),(7,'Vietnam'),(8,'Morocco'),(9,'Iceland'),(10,'Greece');
CREATE TEMP TABLE stamp_trips (n int, who text, trip_id uuid);
INSERT INTO stamp_trips SELECT n, w, tests.create_trip(tests.user_id(w), 20, 3, 'a2c', 'UTC', 'UTC')
FROM places CROSS JOIN (VALUES ('window'), ('athome')) x(w);
UPDATE public.trips SET room = 'window_seat', play_mode = 'solo'
WHERE id IN (SELECT trip_id FROM stamp_trips WHERE who = 'window');
INSERT INTO public.passport_stamps (user_id, trip_id, kind, country, culture, stamped_on, room, solo)
SELECT tests.user_id(st.who), st.trip_id,
       CASE st.who WHEN 'window' THEN 'international' ELSE 'postcard' END,
       p.country, CASE st.who WHEN 'athome' THEN p.country END, current_date - 10,
       CASE st.who WHEN 'window' THEN 'window_seat' ELSE 'explore_culture' END, st.who = 'window'
FROM stamp_trips st JOIN places p USING (n);
SELECT trip_private.refresh_passport(tests.user_id('window'));
SELECT trip_private.refresh_passport(tests.user_id('athome'));

SELECT tests.authenticate_as(tests.user_id('window'));
SELECT is((SELECT passport_junkie FROM trip_private.junkie_rank(tests.user_id('window'))), true,
          'Window Seat stamps in 10 countries make a Passport Junkie (option 1: the badge is the level)');
SELECT tests.clear_authentication();

SELECT tests.authenticate_as(tests.user_id('athome'));
SELECT is((SELECT passport_junkie FROM trip_private.junkie_rank(tests.user_id('athome'))), false,
          '10 at-home culture postcards are not 10 countries');
SELECT tests.clear_authentication();

SELECT * FROM finish();
ROLLBACK;
