{%- set schema_name,
        item_table_name, 
        item_fund_table_name
        = 'shopify_raw', 'order_line', 'order_line_refund' -%}
{%- set item_selected_fields = [
    "order_id",
    "id",
    "product_id",
    "variant_id",
    "title",
    "variant_title",
    "name",
    "price",
    "quantity",
    "sku",
    "fulfillable_quantity",
    "fulfillment_status",
    "gift_card",
    "index",
    "requires_shipping",
    "total_discount"
] -%}
{%- set item_refund_selected_fields = [
    "order_line_id",
    "refund_id",
    "quantity",
    "subtotal"
] -%}
{#- Fulfillment is only synced for some clients. Only wire it in when both raw tables exist. -#}
{%- set fulfillment_selected_fields = [
    "id",
    "created_at",
    "status"
] -%}
{%- set order_line_raw_tables = dbt_utils.get_relations_by_pattern('shopify_raw%', 'order_line') -%}
{%- set fulfillment_order_line_raw_tables = dbt_utils.get_relations_by_pattern('shopify_raw%', 'fulfillment_order_line') -%}
{%- set fulfillment_raw_tables = dbt_utils.get_relations_by_pattern('shopify_raw%', 'fulfillment') -%}
{%- set has_fulfillment = (fulfillment_order_line_raw_tables | length > 0) and (fulfillment_raw_tables | length > 0) -%}

{#- Line discounts live in two places: order_line.total_discount misses most code and automatic discounts, and discount_allocation
    (complete) stopped syncing on 2026-06-25 and does not exist for every client. Use the larger of the two. -#}
{%- set discount_allocation_raw_tables = dbt_utils.get_relations_by_pattern('shopify_raw%', 'discount_allocation') -%}
{%- set has_discount_allocation = discount_allocation_raw_tables | length > 0 -%}
WITH order_line_raw_data AS 
    ({{ dbt_utils.union_relations(relations = order_line_raw_tables) }}),
    items AS 
    (SELECT 
        {% for column in item_selected_fields -%}
        {{ get_shopify_clean_field(item_table_name, column)}}
        {%- if not loop.last %},{% endif %}
        {% endfor %}
    FROM order_line_raw_data
    ),
    order_line_refund_raw_data AS 
    ({{ get_shopify_refund_line_items() }}),
    refund_raw AS 
    (SELECT 
        
        {% for column in item_refund_selected_fields -%}
        {{ get_shopify_clean_field(item_fund_table_name, column)}}
        {%- if not loop.last %},{% endif %}
        {% endfor %}
    FROM order_line_refund_raw_data
    ),
    refund AS
    (SELECT
        order_line_id,
        SUM(refund_quantity) as refund_quantity,
        SUM(refund_subtotal) as refund_subtotal
    FROM refund_raw
    GROUP BY order_line_id
    )

    {%- if has_fulfillment %}
    ,fulfillment_order_line_raw_data AS
    ({{ dbt_utils.union_relations(relations = fulfillment_order_line_raw_tables) }}),

    fulfillment_raw_data AS
    ({{ dbt_utils.union_relations(relations = fulfillment_raw_tables) }}),

    fulfillment_staging AS
    (SELECT
        {% for field in fulfillment_selected_fields -%}
        {{ get_shopify_clean_field('fulfillment', field) }}
        {%- if not loop.last %},{% endif %}
        {% endfor %}
    FROM fulfillment_raw_data
    ),

    -- line-grain fulfillment date = first successful fulfillment containing that line
    fulfillment_lines AS
    (SELECT
        fol.order_line_id,
        MIN(CASE WHEN fs.status = 'success' THEN fs.created_at END)::date as fulfillment_date
    FROM fulfillment_order_line_raw_data fol
    JOIN fulfillment_staging fs ON fol.fulfillment_id = fs.id
    GROUP BY 1
    )
    {%- endif %}

    {%- if has_discount_allocation %}
    ,line_discount AS
    (SELECT order_line_id, SUM(amount) as allocated_discount
    FROM ({{ dbt_utils.union_relations(relations = discount_allocation_raw_tables) }})
    GROUP BY 1
    )
    {%- endif %}

    -- Which lines are products the customer chose. Shipping protection, carbon offsets, fees, deposits, memberships and
    -- downloads do not ship; samples and gifts have no price or are fully discounted (some are charged $0.01).
    -- product_id is not used: it is also null for real products that were deleted from the store.
    ,product_candidates AS
    (SELECT order_id, order_line_id, index,
        price - COALESCE(GREATEST(COALESCE(line_total_discount,0)
            {%- if has_discount_allocation %}, COALESCE(allocated_discount,0){% endif %}) / NULLIF(quantity,0), 0) >= 1 as is_paid
    FROM items
    {%- if has_discount_allocation %}
    LEFT JOIN line_discount USING(order_line_id)
    {%- endif %}
    WHERE COALESCE(gift_card, false) = false
    AND COALESCE(requires_shipping, true) = true
    AND price >= 1
    AND COALESCE(product_title,'') !~* '{{ var("non_product_titles") }}'
    ),

    -- A fully discounted line only counts when nothing in the order was paid (a rental with the first month free, a 100% code).
    products AS
    (SELECT order_line_id,
        ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY index, order_line_id) as product_index
    FROM
        (SELECT *, MAX(CASE WHEN is_paid THEN 1 ELSE 0 END) OVER (PARTITION BY order_id) as has_paid_product
        FROM product_candidates)
    WHERE is_paid OR has_paid_product = 0
    )

SELECT *,
    quantity - refund_quantity as net_quantity,
    price * quantity - refund_subtotal as net_subtotal,
    order_line_id as unique_key
FROM items
LEFT JOIN refund USING(order_line_id)
LEFT JOIN products USING(order_line_id)
{%- if has_fulfillment %}
LEFT JOIN fulfillment_lines USING(order_line_id)
{%- endif %}
