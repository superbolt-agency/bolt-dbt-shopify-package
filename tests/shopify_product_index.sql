-- both columns must number the same lines 1..n per order, and never a line that cannot be a product
SELECT order_id
FROM {{ ref('shopify_line_items') }}
GROUP BY 1
HAVING COUNT(product_index) != COUNT(DISTINCT product_index)
OR COUNT(product_index) != COALESCE(MAX(product_index),0)
OR COUNT(product_index) != COUNT(DISTINCT product_price_rank)
OR COUNT(product_index) != COALESCE(MAX(product_price_rank),0)
OR SUM(CASE WHEN product_index IS NOT NULL AND (gift_card OR NOT requires_shipping OR price < 1) THEN 1 ELSE 0 END) > 0
