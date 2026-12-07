drop view if exists v_standings;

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
    get_last_week_results_for_picker(picker_id, year) as last_week_results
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