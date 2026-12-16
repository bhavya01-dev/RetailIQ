# RetailIQ findings: DRAFT, to verify

> **DRAFT, to verify.** These are first readings of the Phase 3 SQL results, not final insights. Each finding names the query behind it (see [docs/sql_catalog.md](../docs/sql_catalog.md)). They become the business insights report in Phase 4, after a second check.

Money is BRL, product sales exclude freight, and only counted orders are included (not canceled or unavailable, and with items). Delivery and review figures cover the 96,470 delivered orders that have a delivery date. Trend comparisons use complete months only (January 2017 to August 2018).

| # | Finding | Key numbers | Query |
| ---: | --- | --- | --- |
| 1 | **Sales more than doubled year on year, then flattened in 2018.** | January to August 2018: 7.34M vs 3.08M in the same months of 2017 (+138.3%). Every 2018 month sits between 0.84M and 0.99M, with no further growth. | Q06, Q07 |
| 2 | **Black Friday 2017 was the peak month, and delivery suffered for it.** | November 2017: 1,003,862 (+52.1% month over month), the only month above 1M. On-time rate fell to 87.6%, against 95.6% to 97.2% in August to October 2017. | Q07, Q24 |
| 3 | **Late deliveries destroy review scores.** This is the strongest pattern in the data. | Average review: 4.29 when on time, 3.29 when 1 to 3 days late, 1.86 when 4 or more days late. 74.7% of the 4+ days late orders score 2 or less, against 9.2% when on time. | Q26 |
| 4 | **Almost nobody comes back.** | 96.96% of customers bought once. The repeat rate is 3.04% (2,887 of 94,983). In every cohort, fewer than 0.8% buy again in the following month (maximum 0.71%). 823 of the 2,887 repeat customers placed all their orders on the same day, which looks like split baskets rather than loyalty. | Q16, Q17, Q21 |
| 5 | **A fifth of customers bring in more than half of sales.** | The 19,197 high-value customers (spend of at least 179.90, the top 20% with ties) produce 56.9% of product sales. Repeat buyers (Champions and Loyal) spend about twice as much: 268.89 and 253.47, against about 138 for one-time buyers. | Q19, Q20 |
| 6 | **Sales depend on a small group of sellers.** | The top 10% of sellers (306 of 3,053) make 67.5% of sales, and the top 20% make 82.6%. | Q23 |
| 7 | **Demand is concentrated in the South-East.** | São Paulo alone is 38.3% of sales. SP, RJ and MG together are 63.4%. | Q10 |
| 8 | **The North-East gets the worst delivery service.** | Nordeste on-time rate is 87.3%, against 93.9% in Sudeste and 94.1% in Sul. The worst state is Alagoas at 78.6%. Delivery takes 19.9 days on average in Nordeste, against 10.7 in Sudeste. | Q25 |
| 9 | **Delivery estimates are very cautious, yet 6.8% of orders still arrive late.** | On average, orders arrive 11.9 days *before* the estimated date, and delivery takes 12.5 days. The on-time rate is 93.2% overall but dropped to 85.9% and 81.0% in February and March 2018. | Q24 |
| 10 | **18 of 74 categories make 80% of sales, and freight weighs heavily on some.** | health_beauty (9.3%) and watches_gifts (8.9%) lead. watches_gifts ranks 7th by units but 2nd by sales (average price 200.70). Freight is 16.6% of product sales overall, but 29.5% in electronics and 36.7% in christmas_supplies. | Q11, Q14, Q15 |

## Caveats to check before these become insights

- **Correlation, not cause (finding 3).** Late orders get worse reviews, but this data cannot prove that lateness *causes* the low score. Product or seller problems could drive both.
- **Late-2018 delivery figures are flattered (findings 8 and 9).** Orders bought in mid and late 2018 only count if they were delivered before the data ends, which favours fast deliveries. Average delivery time drops to 7.7 days in August 2018 partly for this reason.
- **The cause of the February and March 2018 delivery dip is unknown.** The data has no carrier or event information, so the report must not guess.
- **Small states (finding 8).** Some states have fewer than 300 delivered orders. Rates there move a lot with a few orders.
- **The repeat rate depends on the definition (finding 4).** *Decided at Checkpoint B:* the definition stays at **2 or more counted orders** (architecture section 8.2), so the official rate is 3.04%. The 823 same-day repeaters are reported as a caveat rather than removed. That keeps one definition across SQL, exports and Tableau, and it follows the architecture's metric table. The report should say that about 28% of repeat customers may be split baskets, so real loyalty is probably lower than 3.04%.
- **Sales are not profit.** The data has no product costs, so these are sales figures, never margin.
