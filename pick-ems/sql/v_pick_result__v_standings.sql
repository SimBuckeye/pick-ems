drop view if exists v_standings;
drop function if exists func_get_last_week_results_for_picker;
drop view if exists v_pick_result;

create or replace view v_pick_result as
select
    u.nickname as picker,
    u.text_color as picker_text_color,
    u.background_color as picker_background_color,
    p.picker_id as picker_id,
    p.pick_text as pick_text,
    r.name as week,
    r.year as year,
    m.id as matchup_id,
    away_team.name as away_team,
    home_team.name as home_team,
    p.pick_is_home as pick_is_home,
    away_team.is_b1g and home_team.is_b1g as is_b1g,
    m.is_postseason as is_postseason,
    m.is_postseason and (away_team.is_b1g or home_team.is_b1g) as is_b1g_postseason,
    p.created_at as created_at,
    m.matchup_title,
    p.id as pick_id,
    m.round as round,
	m.underdog,
	case
		when m.is_postseason or not away_team.is_b1g or not home_team.is_b1g then 0
		when m.winner_is_home is null then null
		when m.winner_is_home and p.pick_is_home and m.underdog = 'home_underdog' then 2
		when not winner_is_home and not p.pick_is_home and m.underdog = 'away_underdog' then 2
		when m.winner_is_home = p.pick_is_home then 1
	else
		0
	end as points,
	
    case
        when m.winner_is_home is null then null
    else
        m.winner_is_home = p.pick_is_home
    end as is_win,
	away_team.text_color as away_team_text_color,
	away_team.background_color as away_team_background_color,
	home_team.text_color as home_team_text_color,
	home_team.background_color as home_team_background_color
from
    pick as p
    left join matchup as m on p.matchup_id = m.id
    left join auth_user as u on p.picker_id = u.id
    left join team as away_team on m.away_team_id = away_team.id
    left join team as home_team on m.home_team_id = home_team.id
    left join round as r on m.round = r.id;

create or replace function get_last_week_results_for_picker(v_picker_id bigint, v_year int2)
returns text
language sql
as $$
with latest_round as (
  select round.id
  from round
  where state = 'done' and year = v_year and name ~ '^[0-9]+$'
  order by id desc
  limit 1
),
counts as (
  select
    sum(case when vpr.is_win then 1 else 0 end) as wins,
    sum(case when not vpr.is_win then 1 else 0 end) as losses,
    sum(case when vpr.points = 2 then 1 else 0 end) as bonus_points,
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
$$;

create or replace view v_standings as
select
    nickname,
    picker_text_color,
    picker_background_color,
    picker_id,
    t.year,
    b1g_wins,
    b1g_losses,
    case 
      when b1g_wins > 0 or b1g_losses > 0 then b1g_wins::real / (b1g_wins + b1g_losses)::real
      else 0
    end as b1g_percentage,
    total_wins,
    total_losses,
    case
        when total_wins > 0 or total_losses > 0 then total_wins::real / (total_wins + total_losses)::real
        else 0
    end as total_percentage,
    postseason_picks,
    postseason_wins,
    postseason_losses,
    case
        when postseason_wins > 0 or postseason_losses > 0 then postseason_wins::real / (postseason_wins + postseason_losses)::real
        else 0
    end as postseason_percentage,
    coalesce(tb.bonus, 0)::smallint as tiebreaker_bonus,
    t.points as points,
    get_last_week_results_for_picker(picker_id, t.year) as last_week_results
from
(
    select
        u.nickname as nickname,
        u.text_color as picker_text_color,
        u.background_color as picker_background_color,
        u.id as picker_id,
        pr.year as year,
        count(*) filter ( where
            pr.is_win
            and pr.is_b1g
            and not pr.is_postseason
        ) as b1g_wins,
        count(*) filter (where
            not pr.is_win
            and pr.is_b1g
            and not pr.is_postseason
        ) as b1g_losses,
        count(*) filter (where
            pr.is_win
            and not pr.is_postseason
        ) as total_wins,
        count(*) filter (where
            not pr.is_win
            and not pr.is_postseason
        ) as total_losses,
        count(*) filter (where
            pr.is_postseason
            and not pr.is_b1g_postseason
        ) as postseason_picks,
        count(*) filter (where
            pr.is_postseason
            and pr.is_win
        ) as postseason_wins,
        count(*) filter (where
            pr.is_postseason
            and not pr.is_win
        ) as postseason_losses,
        SUM(COALESCE(pr.points, 0)) AS points
    from
        auth_user as u
        left join v_pick_result as pr on u.id = pr.picker_id
    group by nickname, year, u.id
) t
left join tiebreaker as tb on t.picker_id = tb.user_id and t.year = tb.year
where total_losses > 0 or total_wins > 0
order by year desc, b1g_percentage desc, total_percentage desc