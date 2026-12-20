package com.finny.finny;

public class PaymentNoticeCheck {
    public static void main(String[] args) {
        String wx = PaymentNotice.WX;
        String ali = PaymentNotice.ALI;
        PaymentNotice one = PaymentNotice.parse(wx,"微信支付","你已向星光咖啡支付12.30元");
        if (one == null || one.cents != 1230 || !"星光咖啡".equals(one.merchant)) throw new AssertionError();
        if (PaymentNotice.parse(ali,"付款成功","￥0.01").cents != 1) throw new AssertionError();
        if (PaymentNotice.parse(ali,"支付宝","支付成功 35元，商户：地铁").cents != 3500) throw new AssertionError();
        if (PaymentNotice.parse(wx,"微信支付","支付成功，¥5.6").cents != 560) throw new AssertionError();
        String[] reject = {"支付成功 0元","支付成功 12.345元","支付成功 30元 优惠10元",
            "支付成功 100元，已退款","转账成功 100元","向余额充值支付35元","付款失败 35元",
            "验证码123456","提现到账 18元","支付成功 200","收款成功 5元","待支付 12元",
            "你已向好友转账支付12元","支付成功 1.00美元","支付成功 1,200元","支付成功 35元 订单号 1234"};
        for (String s : reject) {
            if (PaymentNotice.parse(wx,"微信支付",s) != null) throw new AssertionError(s);
        }
        if (PaymentNotice.parse("other","微信支付","支付成功 35元") != null) throw new AssertionError();
        if (PaymentNotice.parse(wx,"好友","支付成功 35元") != null) throw new AssertionError();
        System.out.println("Passed " + (reject.length + 6) + " payment notice checks");
    }
}
