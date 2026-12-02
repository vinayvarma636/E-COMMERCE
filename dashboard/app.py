import time
import boto3
import pandas as pd
import streamlit as st

REGION = "us-east-1"
WORKGROUP = "retailpulse"
DATABASE = "retailpulse_db"
athena = boto3.client("athena", region_name=REGION)


@st.cache_data(ttl=600)
def run_query(sql: str) -> pd.DataFrame:
    qid = athena.start_query_execution(
        QueryString=sql,
        QueryExecutionContext={"Database": DATABASE},
        WorkGroup=WORKGROUP,
    )["QueryExecutionId"]
    while True:
        state = athena.get_query_execution(QueryExecutionId=qid)["QueryExecution"]["Status"]["State"]
        if state in ("SUCCEEDED", "FAILED", "CANCELLED"):
            break
        time.sleep(0.5)
    if state != "SUCCEEDED":
        raise RuntimeError(f"Athena query {state}")
    rows, token = [], None
    while True:
        kwargs = {"QueryExecutionId": qid, "MaxResults": 1000}
        if token:
            kwargs["NextToken"] = token
        resp = athena.get_query_results(**kwargs)
        rows += resp["ResultSet"]["Rows"]
        token = resp.get("NextToken")
        if not token:
            break
    header = [c["VarCharValue"] for c in rows[0]["Data"]]
    data = [[c.get("VarCharValue") for c in r["Data"]] for r in rows[1:]]
    return pd.DataFrame(data, columns=header)


st.set_page_config(page_title="RetailPulse", layout="wide")
st.title("RetailPulse: E-commerce Analytics")
st.caption("Data from an AWS data lake: S3, Glue, Athena (batch and streaming)")

# ---- KPIs ----
k = run_query("""
SELECT count(DISTINCT order_id) AS orders,
       round(sum(revenue), 2) AS revenue,
       count(DISTINCT customer_id) AS customers
FROM fact_order_items WHERE status = 'delivered'
""").astype(float).iloc[0]
c1, c2, c3 = st.columns(3)
c1.metric("Delivered orders", f"{int(k['orders']):,}")
c2.metric("Revenue", f"{k['revenue']:,.0f}")
c3.metric("Active customers", f"{int(k['customers']):,}")

# ---- Monthly revenue by category ----
st.subheader("Monthly revenue by category")
m = run_query("""
SELECT d.cal_month, p.category, round(sum(f.revenue), 2) AS revenue
FROM fact_order_items f
JOIN dim_date d ON f.date_key = d.date_key
JOIN dim_product p ON f.product_id = p.product_id
WHERE f.status = 'delivered'
GROUP BY d.cal_month, p.category
""")
m["cal_month"] = m["cal_month"].astype(int)
m["revenue"] = m["revenue"].astype(float)
st.bar_chart(m.pivot(index="cal_month", columns="category", values="revenue").sort_index())

# ---- Daily revenue ----
left, right = st.columns(2)
with left:
    st.subheader("Daily revenue")
    d = run_query("SELECT CAST(order_date AS varchar) AS order_date, revenue FROM daily_revenue ORDER BY order_date")
    d["revenue"] = d["revenue"].astype(float)
    st.line_chart(d.set_index("order_date")["revenue"])

with right:
    st.subheader("Top 10 products by revenue")
    p = run_query("SELECT name, revenue FROM top_products ORDER BY revenue DESC LIMIT 10")
    p["revenue"] = p["revenue"].astype(float)
    st.bar_chart(p.set_index("name")["revenue"])

# ---- Top customers ----
st.subheader("Top 10 customers")
cu = run_query("""
SELECT c.customer_id, c.name, c.city, round(sum(f.revenue), 2) AS total_spent
FROM fact_order_items f
JOIN dim_customer c ON f.customer_id = c.customer_id
WHERE f.status = 'delivered'
GROUP BY c.customer_id, c.name, c.city
ORDER BY total_spent DESC LIMIT 10
""")
st.dataframe(cu, use_container_width=True)

# ---- Streaming funnel ----
st.subheader("Live shopping funnel (streaming events)")
fn = run_query("""
SELECT count_if(event_type = 'view') AS views,
       count_if(event_type = 'add_to_cart') AS add_to_cart,
       count_if(event_type = 'purchase') AS purchases
FROM stream_orders_event
""").astype(int).iloc[0]
st.bar_chart(pd.DataFrame({"events": fn}))