package com.finny.finny;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Only accept complete, single-amount outgoing payment templates. */
final class PaymentNotice {
    static final String WX = "com.tencent.mm";
    static final String ALI = "com.eg.android.AlipayGphone";
    private static final String AMOUNT = "([0-9]{1,9}(?:\\.[0-9]{1,2})?)";
    private static final String MONEY = "(?=[¥￥]|[0-9.]+\\s*元)[¥￥]?\\s*" + AMOUNT + "\\s*元?";
    private static final String NAME = "([\\p{IsHan}A-Za-z0-9（）()·-]{1,36})";
    private static final Pattern PAID = Pattern.compile(
        "^(?:你已向|您已向|向)" + NAME + "\\s*(?:成功支付|付款|支付)\\s*" + MONEY + "[。！!]?$");
    private static final Pattern SUCCESS = Pattern.compile(
        "^(?:微信支付成功|支付宝支付成功|付款成功|支付成功|消费成功|你已支付|您已支付)[：:，,\\s]*" +
        MONEY + "(?:[，,\\s]+(?:收款方|商户)[：:]\\s*" + NAME + ")?[。！!]?$");
    private static final Pattern EXCLUDE = Pattern.compile(
        "验证码|口令|密码|退款|退回|撤销|转账|红包|提现|还款|充值|失败|待支付|预授权|支付中|代付|理财|收款成功|优惠券");

    final String channel, merchant;
    final long cents;

    private PaymentNotice(String channel, String merchant, String value) {
        this.channel = channel;
        this.merchant = merchant == null ? "" : merchant;
        String[] parts = value.split("\\.");
        cents = Long.parseLong(parts[0]) * 100 +
            (parts.length == 1 ? 0 : Integer.parseInt((parts[1] + "0").substring(0, 2)));
    }

    static PaymentNotice parse(String pkg, String title, String text) {
        boolean wx = WX.equals(pkg);
        if (!wx && !ALI.equals(pkg)) return null;
        if (title == null || text == null || title.length() > 24 || text.length() > 160) return null;
        if (wx ? !title.matches("微信支付|微信支付凭证|微信支付成功") :
                 !title.matches("支付宝|支付宝支付成功|付款成功|支付成功|支付助手")) return null;
        if (EXCLUDE.matcher(text).find()) return null;
        String body = text.trim();
        if (title.endsWith("成功") && body.matches("[¥￥0-9].*")) body = "支付成功 " + body;
        String channel = wx ? "微信" : "支付宝";
        Matcher m = PAID.matcher(body);
        PaymentNotice result;
        if (m.matches()) {
            result = new PaymentNotice(channel, m.group(1), m.group(2));
        } else {
            m = SUCCESS.matcher(body);
            if (!m.matches()) return null;
            result = new PaymentNotice(channel, m.group(2), m.group(1));
        }
        return result.cents > 0 ? result : null;
    }
}
