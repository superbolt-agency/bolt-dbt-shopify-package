-- product_index must number an order's products 1..n without gaps, skip every line that cannot be a product,
-- and exist in every order that has at least one line that can be one.
WITH orders AS
    (SELECT order_id,
        COUNT(product_index) as products,
        COUNT(DISTINCT product_index) as distinct_positions,
        COALESCE(MAX(product_index),0) as last_position,
        SUM(CASE WHEN product_index IS NOT NULL AND (gift_card IS TRUE OR requires_shipping IS FALSE OR price < 1) THEN 1 ELSE 0 END) as not_products
    FROM {{ ref('shopify_line_items') }}
    GROUP BY 1
    ),

    missed AS
    (SELECT DISTINCT order_id
    FROM {{ ref('shopify_line_items') }}
    WHERE product_index IS NULL
    AND gift_card IS FALSE AND requires_shipping IS TRUE AND price >= 1
    AND product_title !~* '{{ var("non_product_titles") }}'
    )

SELECT orders.*
FROM orders
LEFT JOIN missed USING(order_id)
WHERE products != distinct_positions
OR products != last_position
OR not_products > 0
OR (missed.order_id IS NOT NULL AND products = 0)
