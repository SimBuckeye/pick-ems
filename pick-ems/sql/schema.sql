

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE EXTENSION IF NOT EXISTS "pg_net" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgsodium";






COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_graphql" WITH SCHEMA "graphql";






CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgjwt" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE TYPE "public"."Round_State" AS ENUM (
    'not_ready',
    'accepting_picks',
    'locked',
    'done'
);


ALTER TYPE "public"."Round_State" OWNER TO "postgres";


CREATE TYPE "public"."Underdog_Type" AS ENUM (
    'home_underdog',
    'away_underdog'
);


ALTER TYPE "public"."Underdog_Type" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."f_on_the_clock"() RETURNS "record"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
  RETURN (
    SELECT
      vs.picker_id as picker_id
    FROM
      (
        SELECT
          pr.picker_id,
          COUNT(*) AS postseason_count
        FROM
          v_pick_result AS pr
        WHERE
          pr.is_postseason = TRUE
          AND pr.is_b1g_postseason = FALSE
        GROUP BY
          pr.picker_id
      ) AS postseason_counts
      right JOIN v_standings AS vs ON postseason_counts.picker_id = vs.picker_id
    ORDER BY
      vs.year DESC,
      postseason_count desc,
      (
        CASE
          WHEN vs.b1g_wins > 0
          OR vs.b1g_losses > 0 THEN vs.b1g_wins::REAL / (vs.b1g_wins + vs.b1g_losses)::REAL
          ELSE 0::REAL
        END
      ) DESC,
      (
        CASE
          WHEN vs.total_wins > 0
          OR vs.total_losses > 0 THEN vs.total_wins::REAL / (vs.total_wins + vs.total_losses)::REAL
          ELSE 0::REAL
        END
      ) DESC
    LIMIT
      1
  );
END;
$$;


ALTER FUNCTION "public"."f_on_the_clock"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."f_users_for_year"("year" smallint) RETURNS bigint[]
    LANGUAGE "plpgsql"
    AS $$ 
    begin
      return distinct picker_id from v_pick_result;
    end;
  $$;


ALTER FUNCTION "public"."f_users_for_year"("year" smallint) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_last_week_results_for_picker"("v_picker_id" bigint, "v_year" smallint) RETURNS "text"
    LANGUAGE "sql"
    AS $_$
with latest_round as (
  select round.id
  from round
  where state = 'done' and year = v_year and name ~ '^[0-9]+$'
  order by id desc
  limit 1
),
counts as (
  select
    coalesce(sum((vpr.points = 1 or vpr.points = 2)::int), 0) as wins,
    coalesce(sum((vpr.is_win = false)::int), 0) as losses,
    coalesce(sum((vpr.points = 2)::int), 0) as bonus_points,
	picker_id
  from v_pick_result vpr
  inner join latest_round lr
	on vpr.round = lr.id
  group by picker_id

)
select 
	case
		when bonus_points > 0 then '(' || wins::text || '-' || losses::text || ' + ' || bonus_points::text || ')'
		else '(' || wins::text || '-' || losses::text || ')'
	end as last_week_record
from counts
where counts.picker_id = v_picker_id;
$_$;


ALTER FUNCTION "public"."get_last_week_results_for_picker"("v_picker_id" bigint, "v_year" smallint) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."insert_matchup"("p_away_team_id" bigint, "p_home_team_id" bigint, "p_datetime" timestamp with time zone, "p_matchup_title" "text", "p_round_id" bigint, "p_underdog" "public"."Underdog_Type" DEFAULT NULL::"public"."Underdog_Type") RETURNS bigint
    LANGUAGE "plpgsql"
    AS $_$
DECLARE
  v_away_is_b1g boolean;
  v_home_is_b1g boolean;
  v_round_name text;
  v_is_b1g boolean;
  v_is_postseason boolean := false;
  v_inserted_id bigint;
BEGIN
  -- Validate teams exist and fetch their is_b1g flags
  SELECT is_b1g INTO v_away_is_b1g FROM public.team WHERE id = p_away_team_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Away team id % does not exist', p_away_team_id;
  END IF;

  SELECT is_b1g INTO v_home_is_b1g FROM public.team WHERE id = p_home_team_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Home team id % does not exist', p_home_team_id;
  END IF;

  -- Determine is_b1g: true only if both teams are is_b1g = true
  v_is_b1g := COALESCE(v_away_is_b1g, false) AND COALESCE(v_home_is_b1g, false);

  -- If a round id was provided, fetch the name and determine postseason
  IF p_round_id IS NOT NULL THEN
    SELECT name INTO v_round_name FROM public.round WHERE id = p_round_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Round id % does not exist', p_round_id;
    END IF;

    -- If round name is purely integer, it's NOT postseason; otherwise it is postseason
    IF v_round_name IS NULL THEN
      -- treat NULL as not postseason
      v_is_postseason := false;
    ELSIF v_round_name ~ '^\d+$' THEN
      v_is_postseason := false;
    ELSE
      v_is_postseason := true;
    END IF;
  END IF;

  -- Insert matchup
  INSERT INTO public.matchup (
    away_team_id,
    home_team_id,
    datetime,
    matchup_title,
    round,
    underdog,
    is_b1g,
    is_postseason,
    created_at
  ) VALUES (
    p_away_team_id,
    p_home_team_id,
    p_datetime,
    p_matchup_title,
    p_round_id,
    p_underdog,
    v_is_b1g,
    v_is_postseason,
    now()
  )
  RETURNING id INTO v_inserted_id;

  RETURN v_inserted_id;
END;
$_$;


ALTER FUNCTION "public"."insert_matchup"("p_away_team_id" bigint, "p_home_team_id" bigint, "p_datetime" timestamp with time zone, "p_matchup_title" "text", "p_round_id" bigint, "p_underdog" "public"."Underdog_Type") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."new_draft_pick_push_notif"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
DECLARE
  m_row public.matchup%ROWTYPE;
  away_team_is_b1g boolean;
  home_team_is_b1g boolean;
  on_the_clock_picker_id bigint;
  on_the_clock_picker_uuid uuid;
  on_the_clock_picker_nickname text;
BEGIN
  -- Load matchup
  SELECT *
    INTO m_row
    FROM public.matchup
   WHERE id = NEW.matchup_id;

  IF NOT FOUND THEN
    -- No matchup found; nothing to do
    RETURN NEW;
  END IF;

  -- If not postseason, do nothing
  IF NOT COALESCE(m_row.is_postseason, false) = true THEN
    RETURN NEW;
  END IF;

  -- Check away team is_b1g
  SELECT t.is_b1g
    INTO away_team_is_b1g
    FROM public.team t
   WHERE t.id = m_row.away_team_id;

  -- If away team missing or is_b1g true -> do nothing
  IF NOT FOUND OR COALESCE(away_team_is_b1g, false) = true THEN
    RETURN NEW;
  END IF;

  -- Check home team is_b1g
  SELECT t.is_b1g
    INTO home_team_is_b1g
    FROM public.team t
   WHERE t.id = m_row.home_team_id;

  -- If home team missing or is_b1g true -> do nothing
  IF NOT FOUND OR COALESCE(home_team_is_b1g, false) = true THEN
    RETURN NEW;
  END IF;

  -- Find on-the-clock picker; postseason_picks should be updated by now
  SELECT vs.picker_id
    INTO on_the_clock_picker_id
    FROM public.v_standings vs
   ORDER BY vs.year DESC,
            vs.postseason_picks ASC,
            vs.points DESC,
            vs.b1g_percentage DESC,
            vs.total_percentage DESC,
            vs.nickname DESC
   LIMIT 1;

  IF NOT FOUND OR on_the_clock_picker_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- Lookup uuid from auth_user
  SELECT au.uuid, au.nickname
    INTO on_the_clock_picker_uuid, on_the_clock_picker_nickname
    FROM public.auth_user au
   WHERE au.id = on_the_clock_picker_id
   LIMIT 1;

  IF NOT FOUND OR on_the_clock_picker_uuid IS NULL THEN
    RETURN NEW;
  END IF;

  -- Insert notification
  INSERT INTO public.notifications (user_id, body)
  VALUES (on_the_clock_picker_uuid, 'You are on the clock!');
  
  INSERT INTO public.notifications (user_id, body)
  VALUES ('e1320165-692d-4453-a49f-a550b83f7373', on_the_clock_picker_nickname || ' is on the clock!');

  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."new_draft_pick_push_notif"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."auth_user" (
    "id" bigint NOT NULL,
    "name" "text" NOT NULL,
    "nickname" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "uuid" "uuid" NOT NULL,
    "text_color" "text" DEFAULT '#FFFFFF'::"text" NOT NULL,
    "background_color" "text" DEFAULT '#000000'::"text" NOT NULL,
    "fcm_token" "text"
);


ALTER TABLE "public"."auth_user" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."current_round" (
    "id" bigint NOT NULL,
    "week" smallint NOT NULL,
    "year" smallint NOT NULL,
    "picks_lock_at" timestamp with time zone NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "week_name" "text" NOT NULL,
    "draft_open" boolean NOT NULL
);


ALTER TABLE "public"."current_round" OWNER TO "postgres";


ALTER TABLE "public"."current_round" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."current_round_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."matchup" (
    "id" bigint NOT NULL,
    "away_team_id" bigint NOT NULL,
    "home_team_id" bigint NOT NULL,
    "datetime" timestamp with time zone,
    "winner_is_home" boolean,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "is_postseason" boolean DEFAULT false NOT NULL,
    "matchup_title" "text",
    "round" bigint NOT NULL,
    "underdog" "public"."Underdog_Type",
    "is_b1g" boolean
);


ALTER TABLE "public"."matchup" OWNER TO "postgres";


ALTER TABLE "public"."matchup" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."matchup_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."notifications" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "body" "text" NOT NULL
);


ALTER TABLE "public"."notifications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."pick" (
    "id" bigint NOT NULL,
    "picker_id" bigint NOT NULL,
    "matchup_id" bigint NOT NULL,
    "pick_is_home" boolean NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "pick_text" "text"
);


ALTER TABLE "public"."pick" OWNER TO "postgres";


ALTER TABLE "public"."pick" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."pick_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."round" (
    "id" bigint NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "year" smallint DEFAULT "date_part"('year'::"text", "now"()) NOT NULL,
    "name" "text" NOT NULL,
    "state" "public"."Round_State" DEFAULT 'not_ready'::"public"."Round_State" NOT NULL
);


ALTER TABLE "public"."round" OWNER TO "postgres";


ALTER TABLE "public"."round" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."round_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."team" (
    "id" bigint NOT NULL,
    "name" "text" NOT NULL,
    "text_color" "text",
    "background_color" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "is_b1g" boolean DEFAULT false NOT NULL,
    "conference" "text",
    "mascot" "text",
    "college_football_data_id" smallint NOT NULL,
    "classification" "text" DEFAULT 'fbs'::"text"
);


ALTER TABLE "public"."team" OWNER TO "postgres";


ALTER TABLE "public"."team" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."team_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."tiebreaker" (
    "id" bigint NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "user_id" bigint NOT NULL,
    "bonus" smallint DEFAULT '1'::smallint NOT NULL,
    "year" smallint NOT NULL
);


ALTER TABLE "public"."tiebreaker" OWNER TO "postgres";


ALTER TABLE "public"."tiebreaker" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."tiebreaker_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



ALTER TABLE "public"."auth_user" ALTER COLUMN "id" ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME "public"."user_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE OR REPLACE VIEW "public"."v_matchup" AS
 SELECT "away_team"."name" AS "away_team_name",
    "home_team"."name" AS "home_team_name",
    "m"."winner_is_home",
    "r"."name" AS "week",
    "r"."year",
    "m"."id",
    "m"."is_postseason",
    ("m"."is_postseason" AND ("away_team"."is_b1g" OR "home_team"."is_b1g")) AS "is_b1g_postseason",
    "m"."matchup_title",
    "m"."round",
    "m"."underdog",
    COALESCE(( SELECT "count"(*) AS "count"
           FROM "public"."pick"
          WHERE (("pick"."matchup_id" = "m"."id") AND ("pick"."pick_is_home" = false))), (0)::bigint) AS "away_picks",
    COALESCE(( SELECT "count"(*) AS "count"
           FROM "public"."pick"
          WHERE (("pick"."matchup_id" = "m"."id") AND ("pick"."pick_is_home" = true))), (0)::bigint) AS "home_picks"
   FROM ((("public"."matchup" "m"
     LEFT JOIN "public"."team" "away_team" ON (("m"."away_team_id" = "away_team"."id")))
     LEFT JOIN "public"."team" "home_team" ON (("m"."home_team_id" = "home_team"."id")))
     LEFT JOIN "public"."round" "r" ON (("m"."round" = "r"."id")));


ALTER TABLE "public"."v_matchup" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."v_pick_result" AS
 SELECT "u"."nickname" AS "picker",
    "u"."text_color" AS "picker_text_color",
    "u"."background_color" AS "picker_background_color",
    "p"."picker_id",
    "p"."pick_text",
    "r"."name" AS "week",
    "r"."year",
    "m"."id" AS "matchup_id",
    "away_team"."name" AS "away_team",
    "home_team"."name" AS "home_team",
    "p"."pick_is_home",
    ("away_team"."is_b1g" AND "home_team"."is_b1g") AS "is_b1g",
    "m"."is_postseason",
    ("m"."is_postseason" AND ("away_team"."is_b1g" OR "home_team"."is_b1g")) AS "is_b1g_postseason",
    "p"."created_at",
    "m"."matchup_title",
    "p"."id" AS "pick_id",
    "m"."round",
    "m"."underdog",
        CASE
            WHEN ("m"."is_postseason" OR (NOT "away_team"."is_b1g") OR (NOT "home_team"."is_b1g")) THEN 0
            WHEN ("m"."winner_is_home" IS NULL) THEN NULL::integer
            WHEN ("m"."winner_is_home" AND "p"."pick_is_home" AND ("m"."underdog" = 'home_underdog'::"public"."Underdog_Type")) THEN 2
            WHEN ((NOT "m"."winner_is_home") AND (NOT "p"."pick_is_home") AND ("m"."underdog" = 'away_underdog'::"public"."Underdog_Type")) THEN 2
            WHEN ("m"."winner_is_home" = "p"."pick_is_home") THEN 1
            ELSE 0
        END AS "points",
        CASE
            WHEN ("m"."winner_is_home" IS NULL) THEN NULL::boolean
            ELSE ("m"."winner_is_home" = "p"."pick_is_home")
        END AS "is_win",
    "away_team"."text_color" AS "away_team_text_color",
    "away_team"."background_color" AS "away_team_background_color",
    "home_team"."text_color" AS "home_team_text_color",
    "home_team"."background_color" AS "home_team_background_color"
   FROM ((((("public"."pick" "p"
     LEFT JOIN "public"."matchup" "m" ON (("p"."matchup_id" = "m"."id")))
     LEFT JOIN "public"."auth_user" "u" ON (("p"."picker_id" = "u"."id")))
     LEFT JOIN "public"."team" "away_team" ON (("m"."away_team_id" = "away_team"."id")))
     LEFT JOIN "public"."team" "home_team" ON (("m"."home_team_id" = "home_team"."id")))
     LEFT JOIN "public"."round" "r" ON (("m"."round" = "r"."id")));


ALTER TABLE "public"."v_pick_result" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."v_bowl_matchup" AS
 SELECT "m"."away_team_name",
    "m"."home_team_name",
    "m"."winner_is_home",
    "m"."week",
    "m"."year",
    "m"."id",
    "m"."is_postseason",
    "m"."is_b1g_postseason",
    "m"."matchup_title",
    "m"."round",
    "m"."underdog",
    "away_pick"."picker" AS "away_picker",
    "away_pick"."picker_id" AS "away_picker_id",
    "home_pick"."picker" AS "home_picker",
    "home_pick"."picker_id" AS "home_picker_id"
   FROM (("public"."v_matchup" "m"
     LEFT JOIN LATERAL ( SELECT "p"."picker",
            "p"."picker_id"
           FROM "public"."v_pick_result" "p"
          WHERE (("p"."matchup_id" = "m"."id") AND ("p"."pick_is_home" = false))
         LIMIT 1) "away_pick" ON (true))
     LEFT JOIN LATERAL ( SELECT "p"."picker",
            "p"."picker_id"
           FROM "public"."v_pick_result" "p"
          WHERE (("p"."matchup_id" = "m"."id") AND ("p"."pick_is_home" = true))
         LIMIT 1) "home_pick" ON (true))
  WHERE (("m"."is_postseason" = true) AND ("m"."is_b1g_postseason" = false) AND ("m"."week" = 'Bowls'::"text"));


ALTER TABLE "public"."v_bowl_matchup" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."v_notifications" AS
 SELECT "n"."id",
    "n"."user_id",
    "n"."created_at",
    "n"."body",
    "au"."name" AS "user_name"
   FROM ("public"."notifications" "n"
     LEFT JOIN "public"."auth_user" "au" ON (("au"."uuid" = "n"."user_id")));


ALTER TABLE "public"."v_notifications" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."v_round" AS
 SELECT "array_agg"(DISTINCT "round"."name") AS "weeks",
    "round"."year"
   FROM "public"."round"
  WHERE ("round"."name" IS NOT NULL)
  GROUP BY "round"."year"
  ORDER BY "round"."year" DESC;


ALTER TABLE "public"."v_round" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."v_standings" AS
SELECT
    NULL::"text" AS "nickname",
    NULL::"text" AS "picker_text_color",
    NULL::"text" AS "picker_background_color",
    NULL::bigint AS "picker_id",
    NULL::smallint AS "year",
    NULL::bigint AS "b1g_wins",
    NULL::bigint AS "b1g_losses",
    NULL::real AS "b1g_percentage",
    NULL::bigint AS "total_wins",
    NULL::bigint AS "total_losses",
    NULL::real AS "total_percentage",
    NULL::bigint AS "postseason_picks",
    NULL::bigint AS "postseason_wins",
    NULL::bigint AS "postseason_losses",
    NULL::real AS "postseason_percentage",
    NULL::smallint AS "tiebreaker_bonus",
    NULL::bigint AS "points";


ALTER TABLE "public"."v_standings" OWNER TO "postgres";


ALTER TABLE ONLY "public"."auth_user"
    ADD CONSTRAINT "auth_user_uuid_key" UNIQUE ("uuid");



ALTER TABLE ONLY "public"."current_round"
    ADD CONSTRAINT "current_round_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."matchup"
    ADD CONSTRAINT "matchup_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."pick"
    ADD CONSTRAINT "pick_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."round"
    ADD CONSTRAINT "round_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."team"
    ADD CONSTRAINT "team_college_football_data_id_key" UNIQUE ("college_football_data_id");



ALTER TABLE ONLY "public"."team"
    ADD CONSTRAINT "team_name_key" UNIQUE ("name");



ALTER TABLE ONLY "public"."team"
    ADD CONSTRAINT "team_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."tiebreaker"
    ADD CONSTRAINT "tiebreaker_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."auth_user"
    ADD CONSTRAINT "user_pkey" PRIMARY KEY ("id");



CREATE OR REPLACE VIEW "public"."v_standings" AS
 SELECT "t"."nickname",
    "t"."picker_text_color",
    "t"."picker_background_color",
    "t"."picker_id",
    "t"."year",
    "t"."b1g_wins",
    "t"."b1g_losses",
        CASE
            WHEN (("t"."b1g_wins" > 0) OR ("t"."b1g_losses" > 0)) THEN (("t"."b1g_wins")::real / (("t"."b1g_wins" + "t"."b1g_losses"))::real)
            ELSE (0)::real
        END AS "b1g_percentage",
    "t"."total_wins",
    "t"."total_losses",
        CASE
            WHEN (("t"."total_wins" > 0) OR ("t"."total_losses" > 0)) THEN (("t"."total_wins")::real / (("t"."total_wins" + "t"."total_losses"))::real)
            ELSE (0)::real
        END AS "total_percentage",
    "t"."postseason_picks",
    "t"."postseason_wins",
    "t"."postseason_losses",
        CASE
            WHEN (("t"."postseason_wins" > 0) OR ("t"."postseason_losses" > 0)) THEN (("t"."postseason_wins")::real / (("t"."postseason_wins" + "t"."postseason_losses"))::real)
            ELSE (0)::real
        END AS "postseason_percentage",
    (COALESCE(("tb"."bonus")::integer, 0))::smallint AS "tiebreaker_bonus",
    "t"."points"
   FROM (( SELECT "u"."nickname",
            "u"."text_color" AS "picker_text_color",
            "u"."background_color" AS "picker_background_color",
            "u"."id" AS "picker_id",
            "pr"."year",
            "count"(*) FILTER (WHERE ("pr"."is_win" AND "pr"."is_b1g" AND (NOT "pr"."is_postseason"))) AS "b1g_wins",
            "count"(*) FILTER (WHERE ((NOT "pr"."is_win") AND "pr"."is_b1g" AND (NOT "pr"."is_postseason"))) AS "b1g_losses",
            "count"(*) FILTER (WHERE ("pr"."is_win" AND (NOT "pr"."is_postseason"))) AS "total_wins",
            "count"(*) FILTER (WHERE ((NOT "pr"."is_win") AND (NOT "pr"."is_postseason"))) AS "total_losses",
            "count"(*) FILTER (WHERE ("pr"."is_postseason" AND (NOT "pr"."is_b1g_postseason"))) AS "postseason_picks",
            "count"(*) FILTER (WHERE ("pr"."is_postseason" AND "pr"."is_win")) AS "postseason_wins",
            "count"(*) FILTER (WHERE ("pr"."is_postseason" AND (NOT "pr"."is_win"))) AS "postseason_losses",
            "sum"(COALESCE("pr"."points", 0)) AS "points"
           FROM ("public"."auth_user" "u"
             LEFT JOIN "public"."v_pick_result" "pr" ON (("u"."id" = "pr"."picker_id")))
          GROUP BY "u"."nickname", "pr"."year", "u"."id") "t"
     LEFT JOIN "public"."tiebreaker" "tb" ON ((("t"."picker_id" = "tb"."user_id") AND ("t"."year" = "tb"."year"))))
  WHERE (("t"."total_losses" > 0) OR ("t"."total_wins" > 0))
  ORDER BY "t"."year" DESC,
        CASE
            WHEN (("t"."b1g_wins" > 0) OR ("t"."b1g_losses" > 0)) THEN (("t"."b1g_wins")::real / (("t"."b1g_wins" + "t"."b1g_losses"))::real)
            ELSE (0)::real
        END DESC,
        CASE
            WHEN (("t"."total_wins" > 0) OR ("t"."total_losses" > 0)) THEN (("t"."total_wins")::real / (("t"."total_wins" + "t"."total_losses"))::real)
            ELSE (0)::real
        END DESC;



CREATE OR REPLACE TRIGGER "new_draft_pick_push_notif_tr" AFTER INSERT ON "public"."pick" FOR EACH ROW EXECUTE FUNCTION "public"."new_draft_pick_push_notif"();

ALTER TABLE "public"."pick" DISABLE TRIGGER "new_draft_pick_push_notif_tr";



CREATE OR REPLACE TRIGGER "push" AFTER INSERT OR UPDATE ON "public"."notifications" FOR EACH ROW EXECUTE FUNCTION "supabase_functions"."http_request"('https://gurlskirvdndaprqtsfa.supabase.co/functions/v1/push', 'POST', '{"Content-type":"application/json","Authorization":"Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imd1cmxza2lydmRuZGFwcnF0c2ZhIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTcyNzgxMTI4NCwiZXhwIjoyMDQzMzg3Mjg0fQ.V_qcUltKTA-lQoKysHRxD_JL9C5i7zCCBffW7o0zq0k"}', '{}', '1000');



ALTER TABLE ONLY "public"."matchup"
    ADD CONSTRAINT "matchup_away_team_id_fkey" FOREIGN KEY ("away_team_id") REFERENCES "public"."team"("id") ON UPDATE CASCADE ON DELETE CASCADE;



ALTER TABLE ONLY "public"."matchup"
    ADD CONSTRAINT "matchup_home_team_id_fkey" FOREIGN KEY ("home_team_id") REFERENCES "public"."team"("id") ON UPDATE CASCADE ON DELETE CASCADE;



ALTER TABLE ONLY "public"."matchup"
    ADD CONSTRAINT "matchup_round_fkey" FOREIGN KEY ("round") REFERENCES "public"."round"("id") ON UPDATE CASCADE;



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."auth_user"("uuid") ON UPDATE CASCADE ON DELETE SET NULL;



ALTER TABLE ONLY "public"."pick"
    ADD CONSTRAINT "pick_matchup_id_fkey" FOREIGN KEY ("matchup_id") REFERENCES "public"."matchup"("id") ON UPDATE CASCADE ON DELETE CASCADE;



ALTER TABLE ONLY "public"."pick"
    ADD CONSTRAINT "pick_picker_id_fkey" FOREIGN KEY ("picker_id") REFERENCES "public"."auth_user"("id") ON UPDATE CASCADE ON DELETE CASCADE;



ALTER TABLE ONLY "public"."tiebreaker"
    ADD CONSTRAINT "tiebreaker_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."auth_user"("id") ON UPDATE CASCADE ON DELETE CASCADE;



CREATE POLICY "Allow_authenticated_auth_user_updates" ON "public"."auth_user" FOR UPDATE TO "authenticated" USING (true);



CREATE POLICY "Enable insert for authenticated users only" ON "public"."matchup" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Enable insert for authenticated users only" ON "public"."pick" FOR INSERT TO "authenticated" WITH CHECK (true);



CREATE POLICY "Enable read access for all users" ON "public"."auth_user" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Enable read access for all users" ON "public"."current_round" FOR SELECT USING (true);



CREATE POLICY "Enable read access for all users" ON "public"."matchup" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Enable read access for all users" ON "public"."pick" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Enable read access for all users" ON "public"."round" FOR SELECT USING (true);



CREATE POLICY "Enable read access for all users" ON "public"."team" FOR SELECT TO "authenticated" USING (true);



CREATE POLICY "Enable update for authenticated users only" ON "public"."matchup" FOR UPDATE TO "authenticated" USING (true);



ALTER TABLE "public"."auth_user" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."current_round" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."matchup" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."pick" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."round" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."team" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."tiebreaker" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";





GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";




















































































































































































GRANT ALL ON FUNCTION "public"."f_on_the_clock"() TO "anon";
GRANT ALL ON FUNCTION "public"."f_on_the_clock"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."f_on_the_clock"() TO "service_role";



GRANT ALL ON FUNCTION "public"."f_users_for_year"("year" smallint) TO "anon";
GRANT ALL ON FUNCTION "public"."f_users_for_year"("year" smallint) TO "authenticated";
GRANT ALL ON FUNCTION "public"."f_users_for_year"("year" smallint) TO "service_role";



GRANT ALL ON FUNCTION "public"."get_last_week_results_for_picker"("v_picker_id" bigint, "v_year" smallint) TO "anon";
GRANT ALL ON FUNCTION "public"."get_last_week_results_for_picker"("v_picker_id" bigint, "v_year" smallint) TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_last_week_results_for_picker"("v_picker_id" bigint, "v_year" smallint) TO "service_role";



GRANT ALL ON FUNCTION "public"."insert_matchup"("p_away_team_id" bigint, "p_home_team_id" bigint, "p_datetime" timestamp with time zone, "p_matchup_title" "text", "p_round_id" bigint, "p_underdog" "public"."Underdog_Type") TO "anon";
GRANT ALL ON FUNCTION "public"."insert_matchup"("p_away_team_id" bigint, "p_home_team_id" bigint, "p_datetime" timestamp with time zone, "p_matchup_title" "text", "p_round_id" bigint, "p_underdog" "public"."Underdog_Type") TO "authenticated";
GRANT ALL ON FUNCTION "public"."insert_matchup"("p_away_team_id" bigint, "p_home_team_id" bigint, "p_datetime" timestamp with time zone, "p_matchup_title" "text", "p_round_id" bigint, "p_underdog" "public"."Underdog_Type") TO "service_role";



GRANT ALL ON FUNCTION "public"."new_draft_pick_push_notif"() TO "anon";
GRANT ALL ON FUNCTION "public"."new_draft_pick_push_notif"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."new_draft_pick_push_notif"() TO "service_role";



























GRANT ALL ON TABLE "public"."auth_user" TO "anon";
GRANT ALL ON TABLE "public"."auth_user" TO "authenticated";
GRANT ALL ON TABLE "public"."auth_user" TO "service_role";



GRANT ALL ON TABLE "public"."current_round" TO "anon";
GRANT ALL ON TABLE "public"."current_round" TO "authenticated";
GRANT ALL ON TABLE "public"."current_round" TO "service_role";



GRANT ALL ON SEQUENCE "public"."current_round_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."current_round_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."current_round_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."matchup" TO "anon";
GRANT ALL ON TABLE "public"."matchup" TO "authenticated";
GRANT ALL ON TABLE "public"."matchup" TO "service_role";



GRANT ALL ON SEQUENCE "public"."matchup_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."matchup_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."matchup_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."notifications" TO "anon";
GRANT ALL ON TABLE "public"."notifications" TO "authenticated";
GRANT ALL ON TABLE "public"."notifications" TO "service_role";



GRANT ALL ON TABLE "public"."pick" TO "anon";
GRANT ALL ON TABLE "public"."pick" TO "authenticated";
GRANT ALL ON TABLE "public"."pick" TO "service_role";



GRANT ALL ON SEQUENCE "public"."pick_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."pick_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."pick_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."round" TO "anon";
GRANT ALL ON TABLE "public"."round" TO "authenticated";
GRANT ALL ON TABLE "public"."round" TO "service_role";



GRANT ALL ON SEQUENCE "public"."round_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."round_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."round_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."team" TO "anon";
GRANT ALL ON TABLE "public"."team" TO "authenticated";
GRANT ALL ON TABLE "public"."team" TO "service_role";



GRANT ALL ON SEQUENCE "public"."team_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."team_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."team_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."tiebreaker" TO "anon";
GRANT ALL ON TABLE "public"."tiebreaker" TO "authenticated";
GRANT ALL ON TABLE "public"."tiebreaker" TO "service_role";



GRANT ALL ON SEQUENCE "public"."tiebreaker_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."tiebreaker_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."tiebreaker_id_seq" TO "service_role";



GRANT ALL ON SEQUENCE "public"."user_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."user_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."user_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."v_matchup" TO "anon";
GRANT ALL ON TABLE "public"."v_matchup" TO "authenticated";
GRANT ALL ON TABLE "public"."v_matchup" TO "service_role";



GRANT ALL ON TABLE "public"."v_pick_result" TO "anon";
GRANT ALL ON TABLE "public"."v_pick_result" TO "authenticated";
GRANT ALL ON TABLE "public"."v_pick_result" TO "service_role";



GRANT ALL ON TABLE "public"."v_bowl_matchup" TO "anon";
GRANT ALL ON TABLE "public"."v_bowl_matchup" TO "authenticated";
GRANT ALL ON TABLE "public"."v_bowl_matchup" TO "service_role";



GRANT ALL ON TABLE "public"."v_notifications" TO "anon";
GRANT ALL ON TABLE "public"."v_notifications" TO "authenticated";
GRANT ALL ON TABLE "public"."v_notifications" TO "service_role";



GRANT ALL ON TABLE "public"."v_round" TO "anon";
GRANT ALL ON TABLE "public"."v_round" TO "authenticated";
GRANT ALL ON TABLE "public"."v_round" TO "service_role";



GRANT ALL ON TABLE "public"."v_standings" TO "anon";
GRANT ALL ON TABLE "public"."v_standings" TO "authenticated";
GRANT ALL ON TABLE "public"."v_standings" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS  TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES  TO "service_role";






























